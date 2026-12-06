import XCTest
import Foundation
import SwiftUI
import AppKit
import CoreGraphics
import CoreText
import PDFKit
@testable import MarginCore
@testable import ReaderEngine
@testable import MindMapEngine
@testable import ReviewEngine
@testable import MarginUI

/// V3 1:1 MarginNote 4 Offscreen 2x Retina Layout, Pixel & Theme Parity Suite (`M10` Exclusive)
/// Strictly Headless (`AEXUS_HEADLESS_TEST=1`, `NSApplication.ActivationPolicy.prohibited`):
/// - Zero GUI windows, zero foreground activation, zero focus stealing.
/// - Renders all 12 canonical V3 scenes at 2x Retina (`1320x840 pt` -> `2640x1680 px`) via offscreen `NSBitmapImageRep`.
/// - Verifies 5 MarginNote 4 themes (`lightWhite`, `darkBlack`, `softGray`, `warmParchment`, `eyeCareGreen`),
///   16 `defaultExcerptColorTemplate` swatches, zero cloud/paywall strings, authentic MN4 terminology,
///   4-way split orientations, 5 mindmap layout engines, and zero dark-mode hardcoded white-leak regressions.
final class V3OffscreenLayoutParityTests: XCTestCase {

    private var tempDirURL: URL!
    private var documentIndexingScopes: [String: MarginDocumentIndexingScope] = [:]

    @MainActor
    override func setUpWithError() throws {
        try super.setUpWithError()
        setenv("AEXUS_HEADLESS_TEST", "1", 1)
        _ = NSApplication.shared
        NSApplication.shared.setActivationPolicy(.prohibited)

        let base = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("aexus_v3_m10_layout_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        self.tempDirURL = base
    }

    @MainActor
    override func tearDown() async throws {
        for scope in documentIndexingScopes.values {
            await scope.closeAndJoin(cancelPending: true)
        }
        documentIndexingScopes.removeAll()
        ReaderAnnotationSessionController.shared.pendingSelection = nil
        assertZeroVisibleWindows(context: "tearDown")
        if let tempDirURL {
            try? FileManager.default.removeItem(at: tempDirURL)
        }
        try await super.tearDown()
    }

    @MainActor
    private func indexingScope(for database: MarginDatabase) -> MarginDocumentIndexingScope {
        if let existing = documentIndexingScopes[database.databasePath] {
            return existing
        }
        let scope = MarginDocumentIndexingScope()
        documentIndexingScopes[database.databasePath] = scope
        return scope
    }

    // MARK: - Headless Guard & Offscreen 2x Retina Bitmap Renderer

    @MainActor
    private func assertZeroVisibleWindows(context: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(
            NSApplication.shared.activationPolicy(),
            .prohibited,
            "[\(context)] Headless test must stay strictly in .prohibited activation policy",
            file: file,
            line: line
        )
        let visibleWindows = NSApplication.shared.windows.filter { $0.isVisible }
        XCTAssertTrue(
            visibleWindows.isEmpty,
            "[\(context)] Zero visible GUI windows allowed! Found: \(visibleWindows.map(\.title))",
            file: file,
            line: line
        )
    }

    struct RegionRGBStats: Codable, Sendable {
        let meanR: Double
        let meanG: Double
        let meanB: Double
        let meanLuminance: Double
        let stdDevLuminance: Double
        let brightWhiteFraction: Double
        let sampleCount: Int
    }

    struct OffscreenSnapshotMetrics: Codable, Sendable {
        let scene: String
        let theme: String
        let pointWidth: Int
        let pointHeight: Int
        let pixelWidth: Int
        let pixelHeight: Int
        let sidebarStats: RegionRGBStats
        let topBarStats: RegionRGBStats
        let stageStats: RegionRGBStats
        let fnvHash: UInt64
        let exportedPNGPath: String?
    }

    @MainActor
    private func registerAllBridgesIfNeeded() {
        ExportCoordinator.installBridgeHandlers()
        ReaderAnnotationsBootstrap.installAll()
        MindMapCanvasBootstrap.register()
        MindMapEditorOutlineBootstrap.registerIfNeeded()
        ReviewStudioView.registerIntoFacade()
        MarginLibraryBootstrap.register()
        MarginWorkspaceBootstrap.register()
    }

    @MainActor
    private func renderOffscreen2x<V: View>(
        sceneName: String,
        theme: ThemePreset,
        pointSize: CGSize = CGSize(width: 1320, height: 840),
        scale: CGFloat = 2.0,
        exportDir: URL? = nil,
        @ViewBuilder content: () -> V
    ) throws -> (rep: NSBitmapImageRep, hostingView: NSHostingView<AnyView>, metrics: OffscreenSnapshotMetrics) {
        registerAllBridgesIfNeeded()
        let palette = MarginTokens.palette(for: theme)

        let wrapped = AnyView(
            content()
                .frame(width: pointSize.width, height: pointSize.height)
                .background(palette.windowBackground.color)
                .environment(\.workspacePalette, palette)
                .environment(\.mn4WindowIsFullScreen, false)
                .preferredColorScheme(palette.isDark ? .dark : .light)
        )

        let hosting = NSHostingView(rootView: wrapped)
        hosting.appearance = NSAppearance(named: palette.isDark ? .darkAqua : .aqua)
        hosting.frame = NSRect(origin: .zero, size: pointSize)
        hosting.wantsLayer = true
        hosting.layer?.contentsScale = scale

        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.025))
        hosting.layoutSubtreeIfNeeded()

        let pxW = Int(round(pointSize.width * scale))
        let pxH = Int(round(pointSize.height * scale))
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pxW,
            pixelsHigh: pxH,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: pxW * 4,
            bitsPerPixel: 32
        ) else {
            throw NSError(domain: "V3OffscreenLayoutParityTests", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to allocate 2x NSBitmapImageRep"])
        }
        rep.size = pointSize

        // Fill deterministic backdrop first so transparent regions never contain uninitialized bytes
        NSGraphicsContext.saveGraphicsState()
        if let ctx = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.current = ctx
            palette.windowBackground.nsColor.setFill()
            NSRect(origin: .zero, size: pointSize).fill()
        }
        NSGraphicsContext.restoreGraphicsState()

        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        assertZeroVisibleWindows(context: "renderOffscreen2x(\(sceneName), \(theme.rawValue))")

        let sidebarRectPx = CGRect(x: 16, y: 80, width: min(440, pxW / 4), height: max(200, pxH - 160))
        let topBarRectPx = CGRect(x: 0, y: 0, width: pxW, height: min(76, pxH))
        let stageRectPx = CGRect(x: min(500, pxW / 3), y: 100, width: max(300, pxW - 540), height: max(300, pxH - 140))

        let sidebarStats = sampleRegionStats(in: rep, pixelRect: sidebarRectPx)
        let topBarStats = sampleRegionStats(in: rep, pixelRect: topBarRectPx)
        let stageStats = sampleRegionStats(in: rep, pixelRect: stageRectPx)
        let fnv = computeFNV1aSampleHash(in: rep)

        var savedPath: String? = nil
        let envExport = ProcessInfo.processInfo.environment["M10_EXPORT_SNAPSHOTS"] == "1"
        if let dir = exportDir ?? (envExport ? URL(fileURLWithPath: "/tmp/margin_v3_m10_snaps", isDirectory: true) : nil) {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let pngURL = dir.appendingPathComponent("\(sceneName)__\(theme.rawValue)@2x.png")
            if let pngData = rep.representation(using: .png, properties: [:]) {
                try pngData.write(to: pngURL, options: .atomic)
                savedPath = pngURL.path
            }
        }

        let metrics = OffscreenSnapshotMetrics(
            scene: sceneName,
            theme: theme.rawValue,
            pointWidth: Int(pointSize.width),
            pointHeight: Int(pointSize.height),
            pixelWidth: rep.pixelsWide,
            pixelHeight: rep.pixelsHigh,
            sidebarStats: sidebarStats,
            topBarStats: topBarStats,
            stageStats: stageStats,
            fnvHash: fnv,
            exportedPNGPath: savedPath
        )
        return (rep, hosting, metrics)
    }

    private func sampleRegionStats(in rep: NSBitmapImageRep, pixelRect: CGRect, step: Int = 4) -> RegionRGBStats {
        guard let base = rep.bitmapData else {
            return RegionRGBStats(meanR: 0, meanG: 0, meanB: 0, meanLuminance: 0, stdDevLuminance: 0, brightWhiteFraction: 0, sampleCount: 0)
        }
        let bpr = rep.bytesPerRow
        let maxW = rep.pixelsWide
        let maxH = rep.pixelsHigh
        let x0 = max(0, min(maxW - 1, Int(pixelRect.minX)))
        let x1 = max(x0 + 1, min(maxW, Int(pixelRect.maxX)))
        let y0 = max(0, min(maxH - 1, Int(pixelRect.minY)))
        let y1 = max(y0 + 1, min(maxH, Int(pixelRect.maxY)))

        var sumR = 0.0
        var sumG = 0.0
        var sumB = 0.0
        var sumLum = 0.0
        var sumLumSq = 0.0
        var brightWhite = 0
        var count = 0

        var y = y0
        while y < y1 {
            let rowPtr = base.advanced(by: y * bpr)
            var x = x0
            while x < x1 {
                let px = rowPtr.advanced(by: x * 4)
                let r = Double(px[0]) / 255.0
                let g = Double(px[1]) / 255.0
                let b = Double(px[2]) / 255.0
                let lum = 0.2126 * r + 0.7152 * g + 0.0722 * b
                sumR += r
                sumG += g
                sumB += b
                sumLum += lum
                sumLumSq += lum * lum
                if r > 0.94 && g > 0.94 && b > 0.94 {
                    brightWhite += 1
                }
                count += 1
                x += step
            }
            y += step
        }

        guard count > 0 else {
            return RegionRGBStats(meanR: 0, meanG: 0, meanB: 0, meanLuminance: 0, stdDevLuminance: 0, brightWhiteFraction: 0, sampleCount: 0)
        }
        let n = Double(count)
        let meanLum = sumLum / n
        let variance = max(0.0, (sumLumSq / n) - (meanLum * meanLum))
        return RegionRGBStats(
            meanR: sumR / n,
            meanG: sumG / n,
            meanB: sumB / n,
            meanLuminance: meanLum,
            stdDevLuminance: sqrt(variance),
            brightWhiteFraction: Double(brightWhite) / n,
            sampleCount: count
        )
    }

    private func computeFNV1aSampleHash(in rep: NSBitmapImageRep, step: Int = 8) -> UInt64 {
        guard let base = rep.bitmapData else { return 0 }
        let bpr = rep.bytesPerRow
        var hash: UInt64 = 14695981039346656037
        let prime: UInt64 = 1099511628211
        var y = 0
        while y < rep.pixelsHigh {
            let row = base.advanced(by: y * bpr)
            var x = 0
            while x < rep.pixelsWide {
                let px = row.advanced(by: x * 4)
                hash = (hash ^ UInt64(px[0])) &* prime
                hash = (hash ^ UInt64(px[1])) &* prime
                hash = (hash ^ UInt64(px[2])) &* prime
                x += step
            }
            y += step
        }
        return hash
    }

    private func verifyViewTreeGeometry(_ view: NSView, context: String, file: StaticString = #filePath, line: UInt = #line) -> Int {
        var visited = 0
        func walk(_ v: NSView) {
            visited += 1
            XCTAssertTrue(v.frame.origin.x.isFinite && v.frame.origin.y.isFinite, "[\(context)] Non-finite view origin on \(type(of: v))", file: file, line: line)
            XCTAssertTrue(v.frame.size.width.isFinite && v.frame.size.height.isFinite, "[\(context)] Non-finite view size on \(type(of: v))", file: file, line: line)
            XCTAssertGreaterThanOrEqual(v.frame.size.width, 0, "[\(context)] Negative width on \(type(of: v))", file: file, line: line)
            XCTAssertGreaterThanOrEqual(v.frame.size.height, 0, "[\(context)] Negative height on \(type(of: v))", file: file, line: line)
            for sub in v.subviews {
                walk(sub)
            }
        }
        walk(view)
        return visited
    }

    // MARK: - Helper: Synthesize Rich Bilingual Academic PDF & Seed Store

    private func makeShowcaseAcademicPDF(at url: URL, pageCount: Int = 4) throws {
        var mediaBox = CGRect(x: 0, y: 0, width: 595.28, height: 841.89)
        guard let consumer = CGDataConsumer(url: url as CFURL),
              let ctx = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
            XCTFail("Failed to allocate PDF CGContext")
            return
        }

        for p in 0..<pageCount {
            ctx.beginPDFPage(nil)
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            ctx.fill(mediaBox)

            // Crisp header banner & vector diagram box
            ctx.setFillColor(CGColor(red: 0.20, green: 0.51, blue: 0.96, alpha: 0.12))
            ctx.fill(CGRect(x: 48, y: 742, width: 499, height: 48))

            drawPDFText(ctx: ctx, text: "第 \(p + 1) 章：空间外化认知与 FSRS 记忆动力学", size: 19, bold: true, pt: CGPoint(x: 60, y: 758))
            drawPDFText(ctx: ctx, text: "Theorem \(p + 1).1: R(t, S) = (1 + 19/81 * t / S)^(-0.5)", size: 15, bold: false, pt: CGPoint(x: 60, y: 696))
            drawPDFText(ctx: ctx, text: "MarginNote 4 双色带脑图节点通过双向回源定位把碎片阅读转化为结构化知识网络。", size: 13.5, bold: false, pt: CGPoint(x: 60, y: 654))

            // Draw a clean vector node-link diagram in the middle of the page
            ctx.setStrokeColor(CGColor(red: 0.25, green: 0.48, blue: 0.88, alpha: 0.85))
            ctx.setLineWidth(1.6)
            ctx.stroke(CGRect(x: 72, y: 460, width: 180, height: 64))
            ctx.stroke(CGRect(x: 320, y: 495, width: 190, height: 52))
            ctx.stroke(CGRect(x: 320, y: 415, width: 190, height: 52))
            ctx.move(to: CGPoint(x: 252, y: 492))
            ctx.addCurve(to: CGPoint(x: 320, y: 521), control1: CGPoint(x: 286, y: 492), control2: CGPoint(x: 286, y: 521))
            ctx.move(to: CGPoint(x: 252, y: 492))
            ctx.addCurve(to: CGPoint(x: 320, y: 441), control1: CGPoint(x: 286, y: 492), control2: CGPoint(x: 286, y: 441))
            ctx.strokePath()
            drawPDFText(ctx: ctx, text: "核心命题 Card #\(p + 1)", size: 13, bold: true, pt: CGPoint(x: 92, y: 486))
            drawPDFText(ctx: ctx, text: "子分支 A：{{c1::主动回忆}}", size: 12, bold: false, pt: CGPoint(x: 336, y: 516))
            drawPDFText(ctx: ctx, text: "子分支 B：间隔重复 FSRS v5", size: 12, bold: false, pt: CGPoint(x: 336, y: 436))

            ctx.endPDFPage()
        }
        ctx.closePDF()
    }

    private func drawPDFText(ctx: CGContext, text: String, size: CGFloat, bold: Bool, pt: CGPoint) {
        let name = bold ? "PingFangSC-Semibold" : "PingFangSC-Regular"
        let font = CTFontCreateWithName(name as CFString, size, nil)
        let attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(red: 0.11, green: 0.12, blue: 0.14, alpha: 1.0)
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attrs))
        ctx.saveGState()
        ctx.textMatrix = .identity
        ctx.textPosition = pt
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }

    @MainActor
    private func makeSeededStore() throws -> (db: MarginDatabase, store: MarginWorkspaceStore, doc: MarginDocument, ss: StudySet, compositeNode: MindMapNode) {
        let dbURL = tempDirURL.appendingPathComponent("seeded_v3.sqlite")
        let pdf1URL = tempDirURL.appendingPathComponent("01_为什么看懂了不等于学会.pdf")
        let pdf2URL = tempDirURL.appendingPathComponent("02_FSRS记忆稳定性动力学.pdf")
        let trashedPDFURL = tempDirURL.appendingPathComponent("03_归档旧版讲义.pdf")
        try makeShowcaseAcademicPDF(at: pdf1URL, pageCount: 4)
        try makeShowcaseAcademicPDF(at: pdf2URL, pageCount: 3)
        try makeShowcaseAcademicPDF(at: trashedPDFURL, pageCount: 2)

        let db = try MarginDatabase(path: dbURL.path)
        let store = MarginWorkspaceStore(database: db, indexingScope: indexingScope(for: db))

        let rootFolder = store.createFolder(name: "认知科学与记忆工程")
        _ = store.createFolder(name: "FSRS 论文精读", parentID: rootFolder.id)

        let imported = store.importDocuments(urls: [pdf1URL, pdf2URL, trashedPDFURL], intoFolderID: rootFolder.id)
        XCTAssertEqual(imported.count, 3)

        var doc1 = imported[0]
        doc1.tags = ["精读", "重点公式"]
        try db.upsertDocument(doc1)

        var doc2 = imported[1]
        doc2.tags = ["FSRS"]
        try db.upsertDocument(doc2)

        var trashedDoc = imported[2]
        trashedDoc.isTrashed = true
        try db.upsertDocument(trashedDoc)
        store.reloadAll()

        let ss = store.createStudySet(
            title: "认知外化与 FSRS 核心学习集",
            documentIDs: [doc1.id, doc2.id],
            folderID: rootFolder.id,
            openImmediately: true
        )

        let rootID = store.nodes.first?.id
        let (_, nodeAOpt) = store.createExcerpt(
            documentID: doc1.id,
            pageIndex: 0,
            kind: .text,
            text: "主动回忆（{{c1::Active Recall}}）与间隔重复结合可将长期留存率提升至 90% 以上。",
            rects: [CodableRect(x: 0.10, y: 0.72, width: 0.78, height: 0.06, isNormalized: true)],
            colorIndex: 0,
            autoAddNode: true,
            insertAsChild: true
        )
        let nodeA = try XCTUnwrap(nodeAOpt)
        var richNodeA = nodeA
        richNodeA.title = "定理 1.1：主动回忆与 {{c1::合意困难}}"
        richNodeA.tags = ["精读", "重点公式"]
        richNodeA.comments = [
            CommentBlock(kind: .markdown, content: "对照公式 $R(t) = (1 + \\frac{19}{81}\\frac{t}{S})^{-0.5}$ 理解记忆衰减曲线。")
        ]
        store.updateNode(richNodeA)

        let nodeB = try XCTUnwrap(store.createNode(
            title: "纯标题节点：双色带对比分支",
            bodyText: "",
            parentID: rootID,
            colorIndex: 2
        ))
        let nodeC = try XCTUnwrap(store.createNode(
            title: "薄荷绿子节点：回源锚点 P.2",
            bodyText: "支持从脑图一键脉冲回源至 PDF 原文矩形。",
            parentID: nodeB.id,
            colorIndex: 1
        ))
        _ = store.createNode(
            title: "深层叶节点：Cloze 挖空卡",
            bodyText: "FSRS v5 核心状态变量为 {{c1::Stability S}} 与 {{c2::Difficulty D}}。",
            parentID: nodeC.id,
            colorIndex: 3
        )

        // Frame & CrossLink
        let frame = MindMapFrame(
            studySetID: ss.id,
            title: "第一阶段：认知闭环模型",
            nodeIDs: [richNodeA.id, nodeB.id],
            rect: CodableRect(x: 120, y: 100, width: 320, height: 220),
            colorIndex: 15
        )
        try db.upsertFrame(frame)
        let link = CrossLink(
            studySetID: ss.id,
            sourceNodeID: richNodeA.id,
            targetNodeID: nodeC.id,
            label: "双向印证",
            colorIndex: 6
        )
        try db.upsertCrossLink(link)

        // Flashcards + ReviewLog for Review & Heatmap scenes
        let card1 = Flashcard(
            studySetID: ss.id,
            sourceNodeID: richNodeA.id,
            documentID: doc1.id,
            pageIndex: 0,
            questionMode: .titleToContent,
            frontTitle: "定理 1.1：主动回忆与合意困难",
            frontPrompt: "什么是 [ ... ] 的核心记忆增益机制？",
            backContent: "主动检索强化突触提取路径，配合 FSRS v5 动态延长稳定性 S。",
            clozeMarkup: "什么是 {{c1::Active Recall}} 的核心记忆增益机制？",
            colorIndex: 0,
            stability: 4.8,
            difficulty: 5.1,
            reps: 3,
            state: .review,
            dueAt: Date().addingTimeInterval(-600)
        )
        let card2 = Flashcard(
            studySetID: ss.id,
            sourceNodeID: nodeC.id,
            documentID: doc1.id,
            pageIndex: 1,
            questionMode: .titleToContent,
            frontTitle: "MarginNote 4 卡片回源定位对应什么快捷键？",
            frontPrompt: "请回答回源定位快捷键与效果",
            backContent: "⌘L 一键脉冲回源至对应 PDF 页码与高亮坐标。",
            colorIndex: 1,
            stability: 2.5,
            difficulty: 4.4,
            reps: 1,
            state: .learning,
            dueAt: Date().addingTimeInterval(-300)
        )
        try db.upsertFlashcard(card1)
        try db.upsertFlashcard(card2)
        try db.insertReviewLog(ReviewLog(
            cardID: card1.id,
            studySetID: ss.id,
            rating: .good,
            algorithm: .fsrs,
            stateBefore: .learning,
            stabilityBefore: 2.1,
            stabilityAfter: 4.8,
            difficultyBefore: 5.3,
            difficultyAfter: 5.1,
            scheduledDays: 4.0,
            durationMs: 1800,
            reviewedAt: Date().addingTimeInterval(-86_400)
        ))

        let laidOut = MindMapEngineServices.computeLayout(style: .treeRight, nodes: db.listNodes(studySetID: ss.id))
        for n in laidOut {
            try db.upsertNode(n)
        }
        store.reloadAll()
        store.openStudySet(ss)
        return (db, store, doc1, ss, richNodeA)
    }

    // MARK: - 1. Authentic MarginNote 4 Terminology & Zero Cloud/Paywall Audit

    func testZeroCloudZeroPaywallAndAuthenticMN4TerminologyParity() throws {
        // L-03: Exact left-sidebar & top-bar Chinese/English strings
        XCTAssertEqual(MarginMN4Strings.Library.documents, "文档")
        XCTAssertEqual(MarginMN4Strings.Library.mindMapStudy, "学习集")
        XCTAssertEqual(MarginMN4Strings.Library.sidebarMindMap, "学习集")
        XCTAssertTrue(["复习", "复习卡片组"].contains(MarginMN4Strings.Library.reviewDecks))
        XCTAssertEqual(MarginMN4Strings.Library.foldersSection, "文件夹")
        XCTAssertEqual(MarginMN4Strings.Library.tagsSection, "标签")
        XCTAssertEqual(MarginMN4Strings.Library.trash, "回收站", "Must use '回收站' instead of Finder '废纸篓'")
        XCTAssertEqual(MarginMN4Strings.Library.guide, "引导")
        XCTAssertEqual(MarginMN4Strings.Library.settings, "设置")

        XCTAssertEqual(WorkspaceMode.documents.mn4SidebarTitle, "文档")
        XCTAssertEqual(WorkspaceMode.studySets.mn4SidebarTitle, "学习集")
        XCTAssertTrue(["复习", "复习卡片组"].contains(WorkspaceMode.review.mn4SidebarTitle))

        // W-01: Study workspace center 3-segment switcher (`文档 | 脑图 | 复习`)
        XCTAssertEqual(MarginMN4Strings.StudyBar.segmentMindMap, "脑图")
        XCTAssertEqual(MarginMN4Strings.StudyBar.segmentReview, "复习")
        XCTAssertTrue(["文档", "阅读"].contains(MarginMN4Strings.StudyBar.segmentDocument))

        // V-01: Official MarginNote 4 Review 4-grade labels (`重复 / 难 / 良好 / 易`)
        XCTAssertEqual(MarginMN4Strings.Review.rateAgain, "重来")
        XCTAssertEqual(MarginMN4Strings.Review.rateHard, "困难")
        XCTAssertEqual(MarginMN4Strings.Review.rateGood, "良好")
        XCTAssertEqual(MarginMN4Strings.Review.rateEasy, "简单")

        // T-01: 5 classic MN4 UI theme names (`白色 / 棕褐色 / 灰色 / 暗黑 / 绿色`)
        XCTAssertEqual(ThemePreset.lightWhite.mn4ShortTitle, "白色")
        XCTAssertEqual(ThemePreset.lightWhite.canonicalShortTitle, "白色")
        XCTAssertEqual(ThemePreset.darkBlack.mn4ShortTitle, "暗黑")
        XCTAssertEqual(ThemePreset.softGray.mn4ShortTitle, "灰色")
        XCTAssertEqual(ThemePreset.warmParchment.mn4ShortTitle, "棕褐色")
        XCTAssertEqual(ThemePreset.eyeCareGreen.mn4ShortTitle, "绿色")
        XCTAssertEqual(
            ThemePreset.canonicalPickerOrder.map(\.canonicalShortTitle),
            ["白色", "棕褐色", "灰色", "暗黑", "绿色"]
        )

        // Scan UI source tree for forbidden cloud/account/paywall UI strings
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let uiDirs = [
            repoRoot.appendingPathComponent("Sources/MarginUI"),
            repoRoot.appendingPathComponent("Sources/MarginApp")
        ]
        let forbiddenLiterals = [
            "\"iCloud 同步\"",
            "\"iCloud同步\"",
            "\"开启云同步\"",
            "\"登录账号\"",
            "\"升级 Pro\"",
            "\"付费解锁\"",
            "\"订阅会员\""
        ]

        for dir in uiDirs where FileManager.default.fileExists(atPath: dir.path) {
            let enumerator = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil)
            while let fileURL = enumerator?.nextObject() as? URL {
                guard fileURL.pathExtension == "swift" else { continue }
                let src = (try? String(contentsOf: fileURL, encoding: .utf8)) ?? ""
                for banned in forbiddenLiterals {
                    XCTAssertFalse(
                        src.contains(banned),
                        "Forbidden cloud/login/paywall literal \(banned) found in \(fileURL.lastPathComponent)"
                    )
                }
            }
        }
    }

    // MARK: - 2. V3 Geometry Constants, 16 Swatches & 5 Theme Hex/Contrast Invariants

    func testV3GeometryTokensAndSixteenSwatchFiveThemeColorInvariants() {
        // Shelf metrics retain the reference proportions; the shared 32pt primary row
        // matches native traffic lights. Snapshots assert actual-view centerlines.
        XCTAssertEqual(MarginTokens.librarySidebarWidth, 280, accuracy: 1)
        XCTAssertEqual(MarginTokens.topToolbarHeight, 32, accuracy: 0.001)
        XCTAssertEqual(MarginTokens.libraryTopBarHeight, MarginTokens.topToolbarHeight, accuracy: 0.001)
        XCTAssertEqual(MarginTokens.docTabBarHeight, MarginTokens.mindMapSubToolbarHeight, accuracy: 0.001)
        XCTAssertEqual(MarginTokens.sideDrawerWidth, 248, accuracy: 6.0)
        XCTAssertEqual(MarginTokens.cardCornerRadius, 6.5, accuracy: 1.5)
        // Official shelf tiles have a nearly square 3pt edge, distinct from node cards.
        XCTAssertEqual(MarginTokens.libraryCoverCornerRadius, 3, accuracy: 0.25)
        XCTAssertEqual(MarginTokens.quickExcerptSwatchIndices.count, 6)

        // 16-color `defaultExcerptColorTemplate` audit
        XCTAssertEqual(MarginTokens.highlightPalette.count, 16)
        for i in 0..<16 {
            let sw = MarginTokens.swatch(i)
            XCTAssertEqual(sw.index, i)
            XCTAssertFalse(sw.name.isEmpty)
            XCTAssertFalse(sw.englishName.isEmpty)

            let lightBand = sw.headerFill(isDark: false)
            let darkBand = sw.headerFill(isDark: true)
            let lightLum = 0.2126 * lightBand.r + 0.7152 * lightBand.g + 0.0722 * lightBand.b
            let darkLum = 0.2126 * darkBand.r + 0.7152 * darkBand.g + 0.0722 * darkBand.b
            XCTAssertGreaterThan(lightLum, 0.50, "Swatch \(i) light pastel header band too dark (\(lightLum))")
            XCTAssertLessThan(darkLum, 0.42, "Swatch \(i) dark pastel header band too bright (\(darkLum))")
        }

        // 5-Theme exact MN4 ground-truth hex & chromaticity checks
        let light = MarginTokens.palette(for: .lightWhite)
        XCTAssertFalse(light.isDark)
        XCTAssertEqual(light.sidebarBackground.hexString, "#FFFFFF", "White sidebar is sampled from the official MN4 macOS library image")
        XCTAssertEqual(light.cardBackground.hexString, "#FFFFFF")

        let softGray = MarginTokens.palette(for: .softGray)
        XCTAssertTrue(softGray.isDark, "Official MN4 Gray theme (#323232) has dark polarity (isDark == true)")

        let dark = MarginTokens.palette(for: .darkBlack)
        XCTAssertTrue(dark.isDark)
        let darkWinLum = 0.2126 * dark.windowBackground.r + 0.7152 * dark.windowBackground.g + 0.0722 * dark.windowBackground.b
        XCTAssertLessThan(darkWinLum, 0.14)

        let parchment = MarginTokens.palette(for: .warmParchment)
        XCTAssertGreaterThan(parchment.windowBackground.r, parchment.windowBackground.g)
        XCTAssertGreaterThan(parchment.windowBackground.g, parchment.windowBackground.b)

        let green = MarginTokens.palette(for: .eyeCareGreen)
        XCTAssertGreaterThan(green.windowBackground.g, green.windowBackground.r)
        XCTAssertGreaterThan(green.windowBackground.g, green.windowBackground.b)

        // WCAG 2.1 AA text contrast across all 5 themes on cardBackground, sidebarBackground, and windowBackground
        func wcagRelativeLuminance(_ c: MarginRGBA) -> Double {
            func lin(_ v: Double) -> Double {
                v <= 0.04045 ? (v / 12.92) : pow((v + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * lin(c.r) + 0.7152 * lin(c.g) + 0.0722 * lin(c.b)
        }
        for preset in ThemePreset.allCases {
            let p = MarginTokens.palette(for: preset)
            for surface in [p.cardBackground, p.sidebarBackground, p.windowBackground] {
                let sLum = wcagRelativeLuminance(surface)
                let tLum = wcagRelativeLuminance(p.primaryText)
                let ratio = (max(sLum, tLum) + 0.05) / (min(sLum, tLum) + 0.05)
                XCTAssertGreaterThan(ratio, 4.5, "Theme \(preset.rawValue) failed WCAG AA contrast (\(ratio))")
            }
        }
    }

    // MARK: - 3. All 12 Canonical V3 Scenes & 5 Themes Offscreen 2x Retina (`2640x1680`) Audit

    @MainActor
    func testOffscreen2xRetinaRenderingAcrossAllTwelveScenesAndFiveThemes() throws {
        let (_, store, doc, ss, compositeNode) = try makeSeededStore()
        let emptyDB = try MarginDatabase(path: tempDirURL.appendingPathComponent("empty_v3.sqlite").path)
        let emptyStore = MarginWorkspaceStore(database: emptyDB, indexingScope: indexingScope(for: emptyDB))

        let session = ReaderAnnotationSessionController.shared
        let sampleSelection = PendingReaderSelection(
            sourceKind: .textSelection,
            documentID: doc.id,
            pageIndex: 0,
            selectedText: "主动回忆结合双向脉冲回源定位可显著提升长期留存率",
            pageRects: [CodableRect(x: 60, y: 650, width: 380, height: 22, isNormalized: false)],
            overlayAnchorRect: CGRect(x: 820, y: 260, width: 320, height: 26)
        )

        struct SceneSpec {
            let name: String
            let build: @MainActor () -> AnyView
        }

        let scenes: [SceneSpec] = [
            SceneSpec(name: "library-docs") {
                store.openLibrary(section: .documents)
                XCTAssertEqual(store.activeRoute, .library(section: .documents))
                store.libraryViewStyle = .grid
                store.showingTrash = false
                return AnyView(MarginRootWindowView(store: store))
            },
            SceneSpec(name: "library-docs-list") {
                store.openLibrary(section: .documents)
                XCTAssertEqual(store.activeRoute, .library(section: .documents))
                store.libraryViewStyle = .list
                return AnyView(MarginRootWindowView(store: store))
            },
            SceneSpec(name: "library-studysets") {
                store.openLibrary(section: .studySets)
                XCTAssertEqual(store.activeRoute, .library(section: .studySets))
                store.libraryViewStyle = .grid
                return AnyView(MarginRootWindowView(store: store))
            },
            SceneSpec(name: "library-review") {
                store.openLibrary(section: .review)
                XCTAssertEqual(store.activeRoute, .library(section: .review))
                return AnyView(MarginRootWindowView(store: store))
            },
            SceneSpec(name: "library-empty") {
                emptyStore.openLibrary(section: .documents)
                XCTAssertEqual(emptyStore.activeRoute, .library(section: .documents))
                emptyStore.libraryViewStyle = .grid
                return AnyView(MarginRootWindowView(store: emptyStore))
            },
            SceneSpec(name: "study-split") {
                store.openStudySet(ss)
                store.updateActiveStudySet {
                    $0.viewMode = .splitDocAndMindMap
                    $0.splitOrientation = .leftMapRightDoc
                }
                store.isCardInspectorOpen = false
                session.pendingSelection = nil
                return AnyView(MarginRootWindowView(store: store))
            },
            SceneSpec(name: "study-excerpt-bar") {
                store.openStudySet(ss)
                store.updateActiveStudySet { $0.viewMode = .splitDocAndMindMap }
                store.readerToolMode = .selectText
                session.pendingSelection = sampleSelection
                return AnyView(
                    ZStack(alignment: .topLeading) {
                        MarginRootWindowView(store: store)
                        FloatingExcerptActionBar(
                            store: store,
                            session: session,
                            selection: sampleSelection,
                            containerSize: CGSize(width: 1320, height: 840),
                            isWorkspaceRootOverlay: true
                        )
                    }
                )
            },
            SceneSpec(name: "study-pen-box") {
                session.pendingSelection = nil
                store.openStudySet(ss)
                store.updateActiveStudySet { $0.viewMode = .splitDocAndMindMap }
                store.readerToolMode = .pen
                return AnyView(
                    ZStack(alignment: .top) {
                        MarginRootWindowView(store: store)
                        AnnotationToolbarCapsule(store: store, session: session)
                            .padding(.top, 80)
                    }
                )
            },
            SceneSpec(name: "mindmap-detail") {
                session.pendingSelection = nil
                store.readerToolMode = .selectText
                store.openStudySet(ss)
                store.updateActiveStudySet { $0.viewMode = .mindMapOnly }
                store.focusedNodeID = compositeNode.id
                store.selectedNodeIDs = [compositeNode.id]
                return AnyView(MarginRootWindowView(store: store))
            },
            SceneSpec(name: "outline") {
                store.openStudySet(ss)
                store.updateActiveStudySet { $0.viewMode = .splitDocAndOutline }
                return AnyView(MarginRootWindowView(store: store))
            },
            SceneSpec(name: "card-editor") {
                store.openStudySet(ss)
                store.updateActiveStudySet { $0.viewMode = .splitDocAndMindMap }
                store.focusedNodeID = compositeNode.id
                store.editingNodeID = compositeNode.id
                store.isCardInspectorOpen = true
                return AnyView(MarginRootWindowView(store: store))
            },
            SceneSpec(name: "review-card") {
                store.isCardInspectorOpen = false
                store.editingNodeID = nil
                let priorStudy = store.database.getStudySet(id: ss.id)
                store.openReviewDeck(deckID: ss.id)
                XCTAssertEqual(store.activeRoute, .reviewDeck(deckID: ss.id))
                XCTAssertEqual(store.database.getStudySet(id: ss.id), priorStudy, "Review entry preserves the learning layout.")
                return AnyView(MarginRootWindowView(store: store))
            }
        ]

        var allMetrics: [OffscreenSnapshotMetrics] = []
        var lightSceneHashes: [String: UInt64] = [:]

        // 3A. Render all 12 canonical scenes in `lightWhite` at 2x Retina (`2640x1680`)
        store.theme = .lightWhite
        emptyStore.theme = .lightWhite
        for scene in scenes {
            let view = scene.build()
            let (rep, hosting, metrics) = try renderOffscreen2x(sceneName: scene.name, theme: .lightWhite) {
                view
            }
            XCTAssertEqual(rep.pixelsWide, 2640, "[\(scene.name)] Must render exact 2x Retina width 2640px for 1320pt")
            XCTAssertEqual(rep.pixelsHigh, 1680, "[\(scene.name)] Must render exact 2x Retina height 1680px for 840pt")
            let subviewCount = verifyViewTreeGeometry(hosting, context: scene.name)
            XCTAssertGreaterThan(subviewCount, 1, "[\(scene.name)] Expected populated AppKit/SwiftUI view hierarchy")

            let combinedVariance = max(metrics.sidebarStats.stdDevLuminance, max(metrics.topBarStats.stdDevLuminance, metrics.stageStats.stdDevLuminance))
            XCTAssertGreaterThan(
                combinedVariance,
                0.005,
                "[\(scene.name)] Offscreen 2x bitmap appears blank (max stdDevLuminance=\(combinedVariance))"
            )
            lightSceneHashes[scene.name] = metrics.fnvHash
            allMetrics.append(metrics)
        }

        XCTAssertNotEqual(lightSceneHashes["library-docs"], lightSceneHashes["library-docs-list"], "Grid and List views must produce distinct visual renders")
        XCTAssertNotEqual(lightSceneHashes["library-docs"], lightSceneHashes["study-split"], "Library and Study Workspace must produce distinct visual renders")
        XCTAssertNotEqual(lightSceneHashes["study-split"], lightSceneHashes["review-card"], "Split Workspace and Review Studio must produce distinct visual renders")

        // 3B. Render `library-docs` and `study-split` across all 5 MarginNote 4 themes & verify zero white leaks in darkBlack
        var themeHashesLibrary = Set<UInt64>()
        var themeHashesStudy = Set<UInt64>()

        for preset in ThemePreset.allCases {
            store.theme = preset

            store.openLibrary(section: .documents)
            XCTAssertEqual(store.activeRoute, .library(section: .documents))
            store.libraryViewStyle = .grid
            let (_, _, libMetrics) = try renderOffscreen2x(sceneName: "library-docs", theme: preset) {
                MarginRootWindowView(store: store)
            }
            themeHashesLibrary.insert(libMetrics.fnvHash)
            allMetrics.append(libMetrics)

            store.openStudySet(ss)
            store.updateActiveStudySet {
                $0.viewMode = .splitDocAndMindMap
                $0.splitOrientation = .leftMapRightDoc
            }
            let (_, _, studyMetrics) = try renderOffscreen2x(sceneName: "study-split", theme: preset) {
                MarginRootWindowView(store: store)
            }
            themeHashesStudy.insert(studyMetrics.fnvHash)
            allMetrics.append(studyMetrics)

            switch preset {
            case .darkBlack:
                XCTAssertLessThan(
                    libMetrics.sidebarStats.meanLuminance,
                    0.28,
                    "darkBlack library sidebar is too bright (meanLuminance=\(libMetrics.sidebarStats.meanLuminance)) — hardcoded light background leak!"
                )
                XCTAssertLessThan(
                    libMetrics.sidebarStats.brightWhiteFraction,
                    0.05,
                    "darkBlack library sidebar leaked >5% pure white pixels (\(libMetrics.sidebarStats.brightWhiteFraction))"
                )
                XCTAssertLessThan(
                    studyMetrics.topBarStats.meanLuminance,
                    0.30,
                    "darkBlack study top toolbar is too bright (\(studyMetrics.topBarStats.meanLuminance))"
                )
            case .warmParchment:
                XCTAssertGreaterThan(
                    libMetrics.sidebarStats.meanR,
                    libMetrics.sidebarStats.meanB,
                    "warmParchment sidebar must maintain warm sepia R > B tint"
                )
            case .eyeCareGreen:
                XCTAssertGreaterThan(
                    libMetrics.sidebarStats.meanG,
                    libMetrics.sidebarStats.meanR,
                    "eyeCareGreen sidebar must maintain soothing green G > R tint"
                )
            case .softGray:
                XCTAssertLessThan(
                    libMetrics.sidebarStats.meanLuminance,
                    0.35,
                    "softGray (#323232 dark charcoal) sidebar must be dark"
                )
            case .lightWhite:
                XCTAssertGreaterThan(libMetrics.sidebarStats.meanLuminance, 0.70)
            }
        }

        XCTAssertEqual(themeHashesLibrary.count, 5, "All 5 themes must produce distinct library renders")
        XCTAssertEqual(themeHashesStudy.count, 5, "All 5 themes must produce distinct study workspace renders")

        if ProcessInfo.processInfo.environment["M10_EXPORT_SNAPSHOTS"] == "1" {
            let reportURL = URL(fileURLWithPath: "/tmp/margin_v3_m10_snaps/m10_offscreen_metrics.json")
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            try enc.encode(allMetrics).write(to: reportURL, options: .atomic)
        }
    }

    // MARK: - 4. 4-Way Split Orientations & 5 MindMap Layout Engines Geometric Non-Overlap

    @MainActor
    func testFourWaySplitOrientationsAndMindMapFiveLayoutsBoundsIntegrity() throws {
        let (_, store, _, ss, _) = try makeSeededStore()
        store.theme = .lightWhite
        store.openStudySet(ss)
        store.updateActiveStudySet { $0.viewMode = .splitDocAndMindMap }

        var splitHashes = Set<UInt64>()
        for orientation in SplitOrientation.allCases {
            store.updateActiveStudySet { $0.splitOrientation = orientation }
            let (_, hosting, metrics) = try renderOffscreen2x(sceneName: "split-\(orientation.rawValue)", theme: .lightWhite) {
                StudyWorkspaceRootView(store: store)
            }
            _ = verifyViewTreeGeometry(hosting, context: "split-\(orientation.rawValue)")
            splitHashes.insert(metrics.fnvHash)
        }
        XCTAssertGreaterThanOrEqual(splitHashes.count, 3, "4-way split orientations must visually rearrange document and mindmap panes")

        // Verify all 5 MindMap layout engines produce finite, positive-dimensioned, non-collapsing coordinates
        let sourceNodes = store.nodes
        XCTAssertGreaterThanOrEqual(sourceNodes.count, 5)
        for style in MindMapLayoutStyle.allCases {
            let laidOut = MindMapEngineServices.computeLayout(style: style, nodes: sourceNodes)
            XCTAssertEqual(laidOut.count, sourceNodes.count)
            for node in laidOut {
                XCTAssertTrue(node.x.isFinite && node.y.isFinite, "Layout \(style.rawValue) produced non-finite coordinate")
                XCTAssertGreaterThan(node.width, 80, "Layout \(style.rawValue) collapsed card width")
                XCTAssertGreaterThan(node.height, 24, "Layout \(style.rawValue) collapsed card height")
            }
            if style != .freeform {
                // Ensure sibling/parent nodes do not collapse onto identical (x, y) origin
                let uniqueOrigins = Set(laidOut.map { "\(Int(round($0.x))):\(Int(round($0.y)))" })
                XCTAssertEqual(uniqueOrigins.count, laidOut.count, "Layout \(style.rawValue) stacked multiple nodes on identical origin")
            }
        }
    }

    // MARK: - 5. `HeadlessUISnapshotEngine` 12-Scene Bounding-Box & Dark-PDF Zero White-Leak Gate

    @MainActor
    func testHeadlessUISnapshotEngineAndDarkPDFZeroWhiteLeak() throws {
        HeadlessUISnapshotEngine.ensureHeadlessProhibited()
        let snapDB = try MarginDatabase(path: tempDirURL.appendingPathComponent("snap_engine.sqlite").path)
        let snapStore = MarginWorkspaceStore(database: snapDB, indexingScope: indexingScope(for: snapDB))
        HeadlessUISnapshotEngine.seedRichDemoWorkspaceIfEmpty(into: snapStore)

        let outDir = tempDirURL.appendingPathComponent("engine_snaps", isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        for scene in [HeadlessSnapshotScene.libraryDocs, .studySplit, .mindmapDetail, .outline, .reviewCard] {
            let pngURL = outDir.appendingPathComponent("\(scene.rawValue)__lightWhite@2x.png")
            let boundsURL = outDir.appendingPathComponent("\(scene.rawValue)__lightWhite.bounds.json")
            let rep = try HeadlessUISnapshotEngine.renderSnapshot(
                scene: scene,
                theme: .lightWhite,
                store: snapStore,
                size: CGSize(width: 1320, height: 840),
                scale: 2.0,
                outputPNGURL: pngURL,
                outputBoundsJSONURL: boundsURL
            )
            XCTAssertEqual(rep.pixelWidth, 2640)
            XCTAssertEqual(rep.pixelHeight, 1680)
            XCTAssertGreaterThan(rep.nonUniformPixelRatio, 0.01, "[\(scene.rawValue)] Snapshot nonUniformPixelRatio too low")
            XCTAssertGreaterThan(rep.elementCount, 0, "[\(scene.rawValue)] Bounds JSON must contain discovered UI elements")
            XCTAssertTrue(FileManager.default.fileExists(atPath: pngURL.path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: boundsURL.path))
        }

        // Verify `study-split` in `darkBlack` has synchronous dark-filtered PDF page (ZERO blinding white sheet!)
        let darkSplitPNG = outDir.appendingPathComponent("study-split__darkBlack@2x.png")
        let darkRep = try HeadlessUISnapshotEngine.renderSnapshot(
            scene: .studySplit,
            theme: .darkBlack,
            store: snapStore,
            size: CGSize(width: 1320, height: 840),
            scale: 2.0,
            outputPNGURL: darkSplitPNG,
            outputBoundsJSONURL: nil
        )
        XCTAssertEqual(darkRep.pixelWidth, 2640)
        if let bitmap = NSBitmapImageRep(data: try Data(contentsOf: darkSplitPNG)) {
            let rightPDFPaneStats = sampleRegionStats(
                in: bitmap,
                pixelRect: CGRect(x: 1520, y: 220, width: 980, height: 1200)
            )
            XCTAssertLessThan(
                rightPDFPaneStats.meanLuminance,
                0.32,
                "darkBlack right PDF pane leaked bright white paper (meanLuminance=\(rightPDFPaneStats.meanLuminance))"
            )
            XCTAssertLessThan(
                rightPDFPaneStats.brightWhiteFraction,
                0.05,
                "darkBlack right PDF pane leaked >5% pure white pixels (\(rightPDFPaneStats.brightWhiteFraction))"
            )
        }
        assertZeroVisibleWindows(context: "HeadlessUISnapshotEngine")
    }
}
