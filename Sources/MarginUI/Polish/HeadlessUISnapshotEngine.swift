import SwiftUI
import Darwin
import AppKit
import CoreGraphics
import PDFKit
import MarginCore
import ReaderEngine
import MindMapEngine
import ReviewEngine

// MARK: - Pure Background Offscreen 2x Retina Renderer (`ActivationPolicy.prohibited`, Zero Window Flash)

@MainActor
public enum HeadlessUISnapshotEngine {

    private static var didBootstrapBridges = false

    public static func ensureHeadlessProhibited() {
        if NSApplication.shared.activationPolicy() != .prohibited {
            NSApplication.shared.setActivationPolicy(.prohibited)
        }
        MarginHeadlessRuntime.enforceHeadlessHardLock()
        for win in NSApplication.shared.windows {
            win.orderOut(nil)
        }
    }

    public static func ensureBridgesRegistered() {
        guard !didBootstrapBridges else { return }
        didBootstrapBridges = true
        MarginLibraryBootstrap.register()
        MarginWorkspaceBootstrap.register()
        ReaderAnnotationsBootstrap.installAll()
        ReaderEngineBridgeRegistry.shared.makeMainReaderView = { ws in
            AnyView(ReaderAnnotationWorkbenchView(store: ws, includeSideDrawer: false))
        }
        MindMapCanvasBootstrap.register()
        MindMapEditorOutlineBootstrap.registerIfNeeded()
        ReviewStudioView.registerIntoFacade()
        ExportCoordinator.installBridgeHandlers()
    }

    /// Seeds a rich, realistic bilingual CN/EN + Math + Cloze + Frame + CrossLink workspace into an isolated DB when needed.
    public static func seedRichDemoWorkspaceIfEmpty(into store: MarginWorkspaceStore) {
        guard store.documents.filter({ !$0.isTrashed }).isEmpty &&
              store.studySets.filter({ !$0.isTrashed }).isEmpty else {
            return
        }
        let db = store.database
        let fm = FileManager.default
        let mediaDir = db.mediaDirectoryURL
        try? fm.createDirectory(at: mediaDir, withIntermediateDirectories: true)

        let f1 = CategoryFolder(name: "认知科学与精读", iconName: "folder", sortOrder: 0)
        let f2 = CategoryFolder(name: "计算机系统与算法", iconName: "folder", sortOrder: 1)
        try? db.inTransaction {
            try db.upsertFolder(f1)
            try db.upsertFolder(f2)
        }

        let synth1 = mediaDir.appendingPathComponent("01_主动精读与认知重构指南.pdf")
        let synth2 = mediaDir.appendingPathComponent("02_FSRS间隔重复与知识网络.pdf")
        let synth3 = mediaDir.appendingPathComponent("03_知识树结构化拆解实战.pdf")
        let synth4 = mediaDir.appendingPathComponent("04_长期记忆与主动提取训练.pdf")
        synthesizeRichDemoPDF(at: synth1, title: "主动精读与认知重构指南 (Deslauriers 2019)")
        synthesizeRichDemoPDF(at: synth2, title: "FSRS v5 记忆动力学与脑图结构化")
        synthesizeRichDemoPDF(at: synth3, title: "知识树结构化拆解实战")
        synthesizeRichDemoPDF(at: synth4, title: "长期记忆与主动提取训练")
        let pdfURLs: [URL] = [synth1, synth2, synth3, synth4]

        let imported = store.importDocuments(urls: Array(pdfURLs.prefix(2)), intoFolderID: f1.id)
        let rootURLs = Array(pdfURLs.dropFirst(2))
        let rootImported = rootURLs.isEmpty ? [] : store.importDocuments(urls: rootURLs, intoFolderID: nil)
        let extraSynthURL = mediaDir.appendingPathComponent("06_分布式一致性与Raft共识精读.pdf")
        if !fm.fileExists(atPath: extraSynthURL.path) {
            synthesizeRichDemoPDF(at: extraSynthURL, title: "分布式一致性与 Raft 共识算法精读")
        }
        let sysImported = store.importDocuments(urls: [extraSynthURL], intoFolderID: f2.id)

        // Seed 1 authentic Markdown document (unlined editorial cover, zero top color bar)
        let mdSampleURL = mediaDir.appendingPathComponent("04_笔记_间隔效应与FSRS核心推演.md")
        if !fm.fileExists(atPath: mdSampleURL.path) {
            synthesizeDemoMarkdown(at: mdSampleURL)
        }
        // Seed 1 minimal compliant coverless EPUB 3.0 archive (triggers official silver-blue bound `virtualcover`)
        let epubSampleURL = mediaDir.appendingPathComponent("07_记忆巩固与检索练习指南.epub")
        if !fm.fileExists(atPath: epubSampleURL.path) {
            synthesizeReaderDemoEPUB(at: epubSampleURL, title: "记忆巩固与检索练习指南")
        }
        let multiformatImported = store.importDocuments(urls: [mdSampleURL, epubSampleURL], intoFolderID: nil)
        for (offset, var mfDoc) in multiformatImported.enumerated() {
            mfDoc.pageCount = mfDoc.format == .epub ? 6 : 2
            mfDoc.readingProgress = mfDoc.format == .epub ? 0.25 : 0.45
            mfDoc.tags = mfDoc.format == .epub ? ["间隔重复", "EPUB"] : ["FSRS", "推演笔记"]
            mfDoc.updatedAt = Date().addingTimeInterval(Double(-offset - 1))
            try? db.upsertDocument(mfDoc)
        }

        guard let doc1 = imported.first ?? rootImported.first else { return }
        let doc2 = imported.count > 1 ? imported[1] : (rootImported.first ?? doc1)

        var d1 = doc1
        d1.readingProgress = 0.64
        d1.currentPage = 0
        d1.tags = ["认知科学", "主动回忆"]
        d1.bookmarks = [0, 1]
        try? db.upsertDocument(d1)

        if imported.count > 1 {
            var d2 = doc2
            d2.readingProgress = 0.38
            d2.tags = ["卡片精读", "FSRS"]
            try? db.upsertDocument(d2)
        }
        if let r0 = rootImported.first {
            var rd = r0
            rd.readingProgress = 0.52
            rd.tags = ["知识树"]
            try? db.upsertDocument(rd)
        }
        _ = sysImported

        let mountedIDs = Array((imported + rootImported).prefix(3).map(\.id))
        let ss = StudySet(
            title: "主动精读与认知重构",
            documentIDs: mountedIDs,
            activeDocumentID: d1.id,
            layoutStyle: .treeRight,
            splitOrientation: .leftMapRightDoc,
            splitRatio: 0.54,
            viewMode: .splitDocAndMindMap,
            folderID: f1.id,
            tags: ["主动回忆", "FSRS"]
        )

        let ex1 = Excerpt(
            studySetID: ss.id,
            documentID: d1.id,
            pageIndex: 0,
            kind: .text,
            text: "2019 年哈佛大学物理系实验表明：主动学习组的客观测试得分比传统讲座组高出近一个标准差，而被动听讲容易产生知觉流畅性错觉。",
            rects: [CodableRect(x: 64, y: 552, width: 465, height: 42)],
            colorIndex: 1,
            clozeSpans: [
                ClozeSpan(clozeIndex: 1, location: 18, length: 4, answerText: "主动学习", hint: "实验组"),
                ClozeSpan(clozeIndex: 2, location: 54, length: 7, answerText: "知觉流畅性错觉", hint: "元认知偏差")
            ],
            tags: ["哈佛实验"],
            isEmphasis: true
        )
        let ex2 = Excerpt(
            studySetID: ss.id,
            documentID: d1.id,
            pageIndex: 0,
            kind: .text,
            text: "艾宾浩斯遗忘曲线与 Bjork「合意困难」(Desirable Difficulties)：检索练习越适度吃力，长时记忆稳定性 S 增长越显著。",
            rects: [CodableRect(x: 64, y: 444, width: 465, height: 42)],
            colorIndex: 2,
            clozeSpans: [ClozeSpan(clozeIndex: 1, location: 16, length: 4, answerText: "合意困难", hint: "Bjork")],
            tags: ["记忆模型"],
            isEmphasis: true
        )
        let ex3 = Excerpt(
            studySetID: ss.id,
            documentID: doc2.id,
            pageIndex: 0,
            kind: .text,
            text: "将碎片摘录通过左向合并、脑图框（Frame）与跨分支贝塞尔关联线组织为可生长的树状拓扑结构。",
            rects: [CodableRect(x: 72, y: 320, width: 410, height: 32)],
            colorIndex: 15,
            tags: ["知识树"]
        )

        let root = MindMapNode(
            studySetID: ss.id,
            parentID: nil,
            title: "认知科学与主动精读体系",
            bodyText: "",
            documentID: d1.id,
            pageIndex: 0,
            colorIndex: 2,
            x: 48,
            y: 256,
            width: 206,
            height: 44,
            sortOrder: 0
        )
        var n1 = MindMapNode(
            studySetID: ss.id,
            parentID: root.id,
            hasChildMindMap: true,
            title: "一、流畅性错觉与主动学习实证",
            bodyText: ex1.text,
            excerptID: ex1.id,
            documentID: d1.id,
            pageIndex: 0,
            comments: [
                CommentBlock(kind: .plainText, content: "核心推论：看懂 ≠ 提取通路建立；必须引入主动回忆闭环。"),
                CommentBlock(kind: .latex, content: "R(t, S) = (1 + F \\cdot t / S)^C"),
                CommentBlock(kind: .markdown, content: "**自测提示**：先合上原文，用自己的语言复述，再核对摘录与公式。")
            ],
            tags: ["哈佛实验", "重点"],
            colorIndex: 1,
            x: 328,
            y: 54,
            width: 268,
            height: 168,
            sortOrder: 0
        )
        var n2 = MindMapNode(
            studySetID: ss.id,
            parentID: root.id,
            title: "二、合意困难与 FSRS 稳定性演化",
            bodyText: ex2.text,
            excerptID: ex2.id,
            documentID: d1.id,
            pageIndex: 0,
            comments: [CommentBlock(kind: .latex, content: "R(t, S) = (1 + F \\cdot t / S)^C")],
            tags: ["FSRS", "公式"],
            colorIndex: 2,
            x: 328,
            y: 252,
            width: 268,
            height: 164,
            sortOrder: 1
        )
        let n3 = MindMapNode(
            studySetID: ss.id,
            parentID: root.id,
            title: "三、卡片树状重构与跨源综合",
            bodyText: ex3.text,
            excerptID: ex3.id,
            documentID: doc2.id,
            pageIndex: 0,
            tags: ["结构化", "脑图框"],
            colorIndex: 15,
            x: 328,
            y: 446,
            width: 268,
            height: 126,
            sortOrder: 2
        )
        let n1Child = MindMapNode(
            studySetID: ss.id,
            parentID: n1.id,
            childMindMapOwnerID: n1.id,
            title: "划重点遮罩与翻转自测",
            bodyText: "遮挡文档荧光笔与卡片挖空词条，先想再看。",
            documentID: d1.id,
            pageIndex: 0,
            colorIndex: 0,
            x: 668,
            y: 88,
            width: 232,
            height: 98,
            sortOrder: 0
        )
        let n2Child = MindMapNode(
            studySetID: ss.id,
            parentID: n2.id,
            title: "四档评分动态校准下次复习",
            bodyText: "重来 (1) · 困难 (2) · 良好 (3) · 简单 (4)",
            documentID: d1.id,
            pageIndex: 0,
            colorIndex: 8,
            x: 668,
            y: 286,
            width: 232,
            height: 98,
            sortOrder: 0
        )
        n1.linkedNodeIDs = [n2.id]
        n2.linkedNodeIDs = [n1.id]

        var e1 = ex1; e1.linkedNodeID = n1.id
        var e2 = ex2; e2.linkedNodeID = n2.id
        var e3 = ex3; e3.linkedNodeID = n3.id

        let rawNodes = [root, n1, n2, n3, n1Child, n2Child]
        let laidOutNodes = MindMapEngineServices.computeLayout(
            style: .treeRight,
            nodes: rawNodes,
            origin: CGPoint(x: 48, y: 64)
        )
        let framedSet: Set<String> = [n1.id, n2.id]
        let framedPlaced = laidOutNodes.filter { framedSet.contains($0.id) }
        let frameRect: CGRect
        if let firstF = framedPlaced.first?.frameRect {
            frameRect = framedPlaced.dropFirst().reduce(firstF) { $0.union($1.frameRect) }.insetBy(dx: -16, dy: -22)
        } else {
            frameRect = CGRect(x: 314, y: 26, width: 296, height: 404)
        }

        let frame = MindMapFrame(
            studySetID: ss.id,
            title: "核心机制实证组",
            nodeIDs: [n1.id, n2.id],
            rect: CodableRect(frameRect),
            colorIndex: 2
        )
        let link = CrossLink(
            studySetID: ss.id,
            sourceNodeID: n1.id,
            targetNodeID: n2.id,
            label: "机制印证",
            colorIndex: 9,
            style: .curvedArrow
        )

        let ss2 = StudySet(
            title: "分布式系统与共识机制精读",
            documentIDs: sysImported.map(\.id),
            activeDocumentID: sysImported.first?.id ?? d1.id,
            layoutStyle: .treeRight,
            splitOrientation: .leftMapRightDoc,
            splitRatio: 0.52,
            viewMode: .splitDocAndMindMap,
            folderID: f2.id,
            tags: ["分布式", "共识"]
        )
        let ss2Root = MindMapNode(
            studySetID: ss2.id,
            parentID: nil,
            title: "Raft 状态机复制与安全性不变量",
            bodyText: "Leader 选举安全性与日志匹配性质保证了已提交条目绝不丢失。",
            documentID: sysImported.first?.id ?? d1.id,
            pageIndex: 0,
            colorIndex: 10,
            x: 64,
            y: 120,
            width: 248,
            height: 108,
            sortOrder: 0
        )
        let ss3 = StudySet(
            title: "知识结构化与长期记忆卡片库",
            documentIDs: rootImported.map(\.id),
            activeDocumentID: rootImported.first?.id ?? d1.id,
            layoutStyle: .radial,
            splitOrientation: .leftMapRightDoc,
            splitRatio: 0.50,
            viewMode: .splitDocAndMindMap,
            folderID: nil,
            tags: ["知识树", "FSRS"]
        )
        let ss3Root = MindMapNode(
            studySetID: ss3.id,
            parentID: nil,
            title: "卡片树重构四步法",
            bodyText: "切分摘录 -> 提炼标题 -> 建立父子层级 -> 跨分支关联。",
            documentID: rootImported.first?.id ?? d1.id,
            pageIndex: 0,
            colorIndex: 0,
            x: 64,
            y: 120,
            width: 248,
            height: 108,
            sortOrder: 0
        )

        // Seed a real document-owned selection in the isolated demo database.
        // PDFKit supplies its text and page rectangles; no study/node owns this note.
        let standaloneExcerpt: Excerpt? = {
            guard let pdf = PDFDocument(url: URL(fileURLWithPath: d1.filePath)),
                  let page = pdf.page(at: 0), let pageText = page.string,
                  !pageText.isEmpty,
                  let selection = page.selection(for: NSRange(
                    location: 0, length: min(120, (pageText as NSString).length)
                  )),
                  let text = selection.string?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !text.isEmpty else { return nil }
            let lines = selection.selectionsByLine()
            let rects = (lines.isEmpty ? [selection] : lines).compactMap { line -> CodableRect? in
                guard line.pages.contains(where: { $0 === page }) else { return nil }
                let bounds = line.bounds(for: page)
                guard !bounds.isNull, !bounds.isEmpty,
                      bounds.width.isFinite, bounds.height.isFinite else { return nil }
                return CodableRect(bounds, isNormalized: false)
            }
            guard !rects.isEmpty else { return nil }
            return Excerpt(
                studySetID: "", documentID: d1.id, pageIndex: 0,
                text: text, rects: rects, colorIndex: 1,
                tags: ["文档批注"], commentText: "这条批注保存在文档中。"
            )
        }()

        try? db.inTransaction {
            try db.upsertStudySet(ss)
            try db.upsertStudySet(ss2)
            try db.upsertStudySet(ss3)
            for ex in [e1, e2, e3] { try db.upsertExcerpt(ex) }
            if let standaloneExcerpt { try db.upsertExcerpt(standaloneExcerpt) }
            for nd in laidOutNodes { try db.upsertNode(nd) }
            try db.upsertNode(ss2Root)
            try db.upsertNode(ss3Root)
            try db.upsertFrame(frame)
            try db.upsertCrossLink(link)
        }
        _ = try? FlashcardDeckGenerator.generateDeck(
            options: DeckGenerationOptions(studySetID: ss.id, deckName: ss.title),
            in: db
        )
        _ = try? FlashcardDeckGenerator.generateDeck(
            options: DeckGenerationOptions(studySetID: ss2.id, deckName: ss2.title),
            in: db
        )
        _ = try? FlashcardDeckGenerator.generateDeck(
            options: DeckGenerationOptions(studySetID: ss3.id, deckName: ss3.title),
            in: db
        )

        // Seed realistic multi-day ReviewLog history so 365-day Heatmap & 4-Grade Analytics render authentic curves while keeping cards due now
        let generatedCards = db.listFlashcards(studySetID: ss.id)
        if !generatedCards.isEmpty {
            let now = Date()
            let sampleRatings: [ReviewRating] = [.good, .easy, .good, .hard, .good, .easy, .again, .good]
            try? db.inTransaction {
                // Real fixture cards, split into two persisted decks so the production
                // Anki picker and review selector exercise their multi-deck branches.
                // No card content or source-node relationship is replaced.
                if generatedCards.count > 1 {
                    for (index, original) in generatedCards.enumerated() {
                        var card = original
                        card.deckName = index.isMultiple(of: 2) ? "核心概念" : "主动回忆"
                        try db.upsertFlashcard(card)
                    }
                }
                for dayBack in 0..<7 {
                    let revDate = now.addingTimeInterval(Double(-dayBack) * 86_400.0 - 600.0)
                    for slot in 0..<2 {
                        let card = generatedCards[(dayBack + slot) % generatedCards.count]
                        let rating = sampleRatings[(dayBack * 2 + slot) % sampleRatings.count]
                        let log = ReviewLog(
                            cardID: card.id,
                            studySetID: ss.id,
                            rating: rating,
                            algorithm: .fsrs,
                            stateBefore: dayBack > 3 ? .new : .review,
                            stabilityBefore: Double(max(1, 7 - dayBack)),
                            stabilityAfter: Double(max(2, 10 - dayBack + slot * 2)),
                            difficultyBefore: 5.2,
                            difficultyAfter: rating == .easy ? 4.6 : 5.4,
                            scheduledDays: rating == .again ? 0.01 : Double(slot + 2),
                            durationMs: 2400 + slot * 950,
                            reviewedAt: revDate
                        )
                        try db.insertReviewLog(log)
                    }
                }
            }
        }
        store.reloadAll()
    }

    private static func synthesizeRichDemoPDF(at url: URL, title: String) {
        var mediaBox = CGRect(x: 0, y: 0, width: 595, height: 842)
        guard let consumer = CGDataConsumer(url: url as CFURL),
              let ctx = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else { return }
        let lightRef = MarginTokens.palette(for: .lightWhite)
        for pageNum in 1...3 {
            ctx.beginPDFPage(nil)
            ctx.setFillColor(lightRef.cardBackground.cgColor)
            ctx.fill(mediaBox)

            let headerAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 10, weight: .medium),
                .foregroundColor: lightRef.mutedText.nsColor
            ]
            let titleAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 20, weight: .bold),
                .foregroundColor: lightRef.primaryText.nsColor
            ]
            let sectionAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 13.5, weight: .semibold),
                .foregroundColor: lightRef.primaryText.nsColor
            ]
            let bodyStyle = NSMutableParagraphStyle()
            bodyStyle.lineSpacing = 5.5
            bodyStyle.lineBreakMode = .byWordWrapping
            let bodyAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 12.5, weight: .regular),
                .foregroundColor: lightRef.secondaryText.nsColor,
                .paragraphStyle: bodyStyle
            ]
            let monoAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedSystemFont(ofSize: 11.5, weight: .medium),
                .foregroundColor: lightRef.primaryText.nsColor
            ]

            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)

            // Running header & hairline
            NSString(string: "AEXUS READER · 认知科学与深度精读导论").draw(at: NSPoint(x: 64, y: 798), withAttributes: headerAttrs)
            NSString(string: "P. \(pageNum) / 3").draw(at: NSPoint(x: 495, y: 798), withAttributes: headerAttrs)
            ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.10).cgColor)
            ctx.setLineWidth(0.75)
            ctx.move(to: CGPoint(x: 64, y: 790))
            ctx.addLine(to: CGPoint(x: 529, y: 790))
            ctx.strokePath()

            // Page title & accent underline
            NSString(string: "\(title) — 第 \(pageNum) 页").draw(at: NSPoint(x: 64, y: 750), withAttributes: titleAttrs)
            ctx.setFillColor(NSColor.systemBlue.withAlphaComponent(0.75).cgColor)
            ctx.fill(CGRect(x: 64, y: 738, width: 40, height: 3))

            // Section 1
            NSString(string: "一、知觉流畅性错觉与主动学习实证").draw(at: NSPoint(x: 64, y: 706), withAttributes: sectionAttrs)
            NSString(string: "1. 认知流畅性错觉（Illusion of Competence）：当作者行文顺滑、讲解逻辑清晰时，被动通读与机械划线会制造强烈的「我已掌握」错觉，实则大脑只停留在工作记忆跟随阶段，并未建立可独立调用的神经提取通路。").draw(
                in: NSRect(x: 64, y: 618, width: 465, height: 78),
                withAttributes: bodyAttrs
            )

            // Highlight-aligned Paragraph 2 (y=552..594)
            NSString(string: "2. 摘录切分与卡片化：2019 年哈佛大学物理系实验表明，主动学习组的客观测试成绩比传统名师讲座组高出近一个标准差。把长篇 PDF / EPUB 的核心命题切分为原子卡片，并在页边与脑图中重构逻辑，是突破流畅性陷阱的关键。").draw(
                in: NSRect(x: 64, y: 512, width: 465, height: 84),
                withAttributes: bodyAttrs
            )

            // Highlight-aligned Paragraph 3 (y=444..486)
            NSString(string: "3. 合意困难与 FSRS v5 记忆演化：艾宾浩斯遗忘曲线与 Bjork「合意困难」（Desirable Difficulties）揭示，检索练习越适度吃力，长时记忆稳定性 S 的边际增益越显著。通过三参数模型 (D, S, R) 动态调度最佳复习间隔。").draw(
                in: NSRect(x: 64, y: 404, width: 465, height: 84),
                withAttributes: bodyAttrs
            )

            // Section 2 + Formula Callout Box
            NSString(string: "二、FSRS v5 幂律遗忘曲线与检索最优性").draw(at: NSPoint(x: 64, y: 368), withAttributes: sectionAttrs)
            let boxRect = CGRect(x: 64, y: 294, width: 465, height: 58)
            ctx.setFillColor(NSColor.black.withAlphaComponent(0.035).cgColor)
            ctx.addPath(CGPath(roundedRect: boxRect, cornerWidth: 6, cornerHeight: 6, transform: nil))
            ctx.fillPath()
            ctx.setFillColor(NSColor.systemBlue.withAlphaComponent(0.75).cgColor)
            ctx.fill(CGRect(x: 64, y: 300, width: 3, height: 46))
            NSString(string: "R(t, S) = (1 + 19/81 · t / S)^(-0.5)   |   S' = f(D, S, R, G)").draw(
                at: NSPoint(x: 80, y: 326),
                withAttributes: monoAttrs
            )
            NSString(string: "其中 t 为距上次提取的天数，S 为保留率降至 90% 的记忆稳定性，G 为四档回忆评分。").draw(
                at: NSPoint(x: 80, y: 304),
                withAttributes: headerAttrs
            )

            // Section 3
            NSString(string: "三、双栏联动、双向代码与知识资产沉淀").draw(at: NSPoint(x: 64, y: 256), withAttributes: sectionAttrs)
            NSString(string: "在分屏精读视图中，文档中的每一条摘录与页边扩展笔记都与脑图节点保持双向坐标绑定。用户既可以在 XMind 风格画布中拖拽重组、添加总结框与跨节点关系线，也可以随时切换到实时 Markdown / Mermaid 代码视图进行键盘流编辑，最终一键导出为 .xmind、Anki .apkg 或本地增量备份包。").draw(
                in: NSRect(x: 64, y: 140, width: 465, height: 106),
                withAttributes: bodyAttrs
            )

            // Footer
            ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.08).cgColor)
            ctx.setLineWidth(0.5)
            ctx.move(to: CGPoint(x: 64, y: 74))
            ctx.addLine(to: CGPoint(x: 529, y: 74))
            ctx.strokePath()
            NSString(string: "— 第 \(pageNum) 页 —").draw(at: NSPoint(x: 274, y: 50), withAttributes: headerAttrs)

            NSGraphicsContext.restoreGraphicsState()
            ctx.endPDFPage()
        }
        ctx.closePDF()
    }

    private static func synthesizeDemoMarkdown(at url: URL) {
        let md = """
        # 间隔效应与 FSRS 核心推演

        主动提取（Active Recall）通过适度检索困难强化突触稳定性 $S$，抑制知觉流畅性错觉。

        ## 一、三变量记忆动力学
        - **稳定性 $S$**：可提取性 $R$ 从 $100\\%$ 衰减至 $90\\%$ 所需的天数。
        - **难度 $D \\in [1, 10]$**：反映知识节点内在抽象复杂度与干扰强度。
        - **可提取性 $R(t, S)$**：幂律遗忘曲线 $R(t, S) = (1 + F \\cdot t / S)^C$。

        ## 二、四档评分闭环
        每次翻卡根据提取阻力选择「重复」「难」「良好」「易」，实时更新下一轮最优复习间隔。
        """
        try? md.write(to: url, atomically: true, encoding: .utf8)
    }

    private static func synthesizeReaderDemoEPUB(at url: URL, title: String) {
        let headings = ["检索练习与长期巩固", "间隔学习与记忆线索", "解释知识与建立联系", "阅读笔记与主动提问", "复习计划与反馈", "迁移练习与知识应用"]
        let container = """
        <?xml version="1.0" encoding="UTF-8"?>
        <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>
        """
        let manifest = headings.indices.map { "<item id=\"ch\($0)\" href=\"chapter\($0).xhtml\" media-type=\"application/xhtml+xml\"/>" }.joined()
        let spine = headings.indices.map { "<itemref idref=\"ch\($0)\"/>" }.joined()
        let nav = headings.enumerated().map { "<li><a href=\"chapter\($0.offset).xhtml\">第\($0.offset + 1)章 \($0.element)</a></li>" }.joined()
        let opf = """
        <?xml version="1.0" encoding="UTF-8"?>
        <package xmlns="http://www.idpf.org/2007/opf" unique-identifier="BookId" version="3.0">
        <metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:identifier id="BookId">urn:aexus:reader-demo-v16</dc:identifier><dc:title>\(title)</dc:title><dc:language>zh-CN</dc:language></metadata>
        <manifest>\(manifest)<item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/></manifest><spine>\(spine)</spine></package>
        """
        var files: [(String, Data)] = [
            ("mimetype", Data("application/epub+zip".utf8)),
            ("META-INF/container.xml", Data(container.utf8)),
            ("OEBPS/content.opf", Data(opf.utf8)),
            ("OEBPS/nav.xhtml", Data("<html xmlns=\"http://www.w3.org/1999/xhtml\" xmlns:epub=\"http://www.idpf.org/2007/ops\"><head><title>目录</title></head><body><nav epub:type=\"toc\"><ol>\(nav)</ol></nav></body></html>".utf8))
        ]
        for (index, heading) in headings.enumerated() {
            let paragraphs = (1...28).map { number in
                "<p>练习 \(index + 1).\(number)：阅读一段材料后，先合上书，尝试用自己的话解释其中的关键关系。把想起的内容写下来，再回到原文核对遗漏。清楚标记问题、证据和下一步练习，能让每一次复习都有可观察的目标。Reading is an active process: explain, connect, retrieve, and check.</p>"
            }.joined()
            let html = """
            <?xml version="1.0" encoding="UTF-8"?>
            <html xmlns="http://www.w3.org/1999/xhtml" xml:lang="zh-CN"><head><title>第\(index + 1)章 \(heading)</title></head><body>
            <h1>第\(index + 1)章 \(heading)</h1><p><em>Learning through reading · 阅读与思考</em></p>
            <h2>从理解到能够解释</h2><blockquote>用一个新的例子解释概念，再检查它与原文的联系。</blockquote>
            \(paragraphs)<h2>章节小结</h2><ul><li>提出具体问题</li><li>记录证据与例子</li><li>安排下一次检索练习</li></ul></body></html>
            """
            files.append(("OEBPS/chapter\(index).xhtml", Data(html.utf8)))
        }
        if let data = makeStoredZipArchive(entries: files) { try? data.write(to: url, options: .atomic) }
    }

    private static func makeStoredZipArchive(entries: [(name: String, data: Data)]) -> Data? {
        func crc32(_ bytes: Data) -> UInt32 {
            var crc: UInt32 = 0xFFFFFFFF
            for b in bytes {
                var c = (crc ^ UInt32(b)) & 0xFF
                for _ in 0..<8 {
                    c = (c & 1) != 0 ? (0xEDB88320 ^ (c >> 1)) : (c >> 1)
                }
                crc = (crc >> 8) ^ c
            }
            return crc ^ 0xFFFFFFFF
        }
        func appendU16(_ out: inout Data, _ v: UInt16) {
            out.append(UInt8(v & 0xFF))
            out.append(UInt8((v >> 8) & 0xFF))
        }
        func appendU32(_ out: inout Data, _ v: UInt32) {
            out.append(UInt8(v & 0xFF))
            out.append(UInt8((v >> 8) & 0xFF))
            out.append(UInt8((v >> 16) & 0xFF))
            out.append(UInt8((v >> 24) & 0xFF))
        }

        var archive = Data()
        var centralDir = Data()
        for (name, payload) in entries {
            let nameBytes = Data(name.utf8)
            let localOffset = UInt32(archive.count)
            let checksum = crc32(payload)
            let size32 = UInt32(payload.count)

            appendU32(&archive, 0x04034B50)
            appendU16(&archive, 20)
            appendU16(&archive, 0)
            appendU16(&archive, 0)
            appendU16(&archive, 0)
            appendU16(&archive, 0)
            appendU32(&archive, checksum)
            appendU32(&archive, size32)
            appendU32(&archive, size32)
            appendU16(&archive, UInt16(nameBytes.count))
            appendU16(&archive, 0)
            archive.append(nameBytes)
            archive.append(payload)

            appendU32(&centralDir, 0x02014B50)
            appendU16(&centralDir, 20)
            appendU16(&centralDir, 20)
            appendU16(&centralDir, 0)
            appendU16(&centralDir, 0)
            appendU16(&centralDir, 0)
            appendU16(&centralDir, 0)
            appendU32(&centralDir, checksum)
            appendU32(&centralDir, size32)
            appendU32(&centralDir, size32)
            appendU16(&centralDir, UInt16(nameBytes.count))
            appendU16(&centralDir, 0)
            appendU16(&centralDir, 0)
            appendU16(&centralDir, 0)
            appendU16(&centralDir, 0)
            appendU32(&centralDir, 0)
            appendU32(&centralDir, localOffset)
            centralDir.append(nameBytes)
        }

        let cdOffset = UInt32(archive.count)
        let cdSize = UInt32(centralDir.count)
        archive.append(centralDir)

        appendU32(&archive, 0x06054B50)
        appendU16(&archive, 0)
        appendU16(&archive, 0)
        appendU16(&archive, UInt16(entries.count))
        appendU16(&archive, UInt16(entries.count))
        appendU32(&archive, cdSize)
        appendU32(&archive, cdOffset)
        appendU16(&archive, 0)
        return archive
    }

    /// Executes a snapshot workflow inside an auto-cleaned temporary clone environment (`NSTemporaryDirectory()`),
    /// copying `sourceDatabasePath` (+ `-wal` / `-shm`) to `live_snapshot.sqlite` and symlinking `media` -> `sourceMediaDirectoryURL`
    /// when `isDemo == false` so the live SQLite database experiences 100% zero writes or mtime changes.
    public static func withIsolatedSnapshotStore<T>(
        sourceDatabasePath: String?,
        sourceMediaDirectoryURL: URL?,
        isDemo: Bool,
        body: (MarginWorkspaceStore, URL) throws -> T
    ) throws -> T {
        ensureHeadlessProhibited()
        let fm = FileManager.default
        let tempEnvDir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("aexus_ui_snapshot_env_\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempEnvDir, withIntermediateDirectories: true)
        let tempDBPath = tempEnvDir.appendingPathComponent(isDemo ? "demo.sqlite" : "live_snapshot.sqlite").path
        let priorMarginDBEnv = getenv("AEXUS_MARGIN_DB").map { String(cString: $0) }
        setenv("AEXUS_MARGIN_DB", tempDBPath, 1)
        defer {
            if let priorMarginDBEnv {
                setenv("AEXUS_MARGIN_DB", priorMarginDBEnv, 1)
            } else {
                unsetenv("AEXUS_MARGIN_DB")
            }
            Darwin.unlink(tempEnvDir.appendingPathComponent("media").path)
            Darwin.unlink(tempEnvDir.appendingPathComponent("Media").path)
            try? fm.removeItem(at: tempEnvDir)
        }

        let targetStore: MarginWorkspaceStore
        if isDemo {
            let demoDB = try MarginDatabase(path: tempDBPath)
            targetStore = MarginWorkspaceStore(
                database: demoDB,
                indexingScope: MarginDocumentIndexingScope(executionPolicy: .synchronous),
                preferencePersistencePolicy: .synchronous
            )
            seedRichDemoWorkspaceIfEmpty(into: targetStore)
        } else {
            let cloneSQLiteURL = URL(fileURLWithPath: tempDBPath)
            if let srcPath = sourceDatabasePath, fm.fileExists(atPath: srcPath) {
                try fm.copyItem(atPath: srcPath, toPath: cloneSQLiteURL.path)
                for suffix in ["-wal", "-shm"] {
                    let sidecarSrc = srcPath + suffix
                    if fm.fileExists(atPath: sidecarSrc) {
                        try? fm.copyItem(atPath: sidecarSrc, toPath: cloneSQLiteURL.path + suffix)
                    }
                }
            }
            if let mediaDir = sourceMediaDirectoryURL, fm.fileExists(atPath: mediaDir.path) {
                let lowerLink = tempEnvDir.appendingPathComponent("media")
                let upperLink = tempEnvDir.appendingPathComponent("Media")
                try? fm.createSymbolicLink(at: lowerLink, withDestinationURL: mediaDir)
                if !fm.fileExists(atPath: upperLink.path) {
                    try? fm.createSymbolicLink(at: upperLink, withDestinationURL: mediaDir)
                }
            }
            let cloneDB = try MarginDatabase(path: cloneSQLiteURL.path)
            targetStore = MarginWorkspaceStore(
                database: cloneDB,
                indexingScope: MarginDocumentIndexingScope(executionPolicy: .synchronous),
                preferencePersistencePolicy: .synchronous
            )
        }
        return try body(targetStore, tempEnvDir)
    }

    public static func renderSnapshot(
        scene: HeadlessSnapshotScene,
        theme: ThemePreset,
        store: MarginWorkspaceStore,
        size: CGSize = CGSize(width: 1320, height: 840),
        scale: CGFloat = 2.0,
        outputPNGURL: URL,
        outputBoundsJSONURL: URL? = nil,
        allowDemoSeedWhenEmpty: Bool = false
    ) throws -> HeadlessSnapshotItemReport {
        ensureHeadlessProhibited()
        let dock: MN4PenBoxDockEdge? = scene == .studyPenBox ? .top
            : scene == .studyPenBoxLeft ? .leading : nil
        return try ReaderSnapshotRenderingContext.withPenBoxDock(dock) {
            try renderSnapshotInReaderScope(
                scene: scene, theme: theme, store: store, size: size, scale: scale,
                outputPNGURL: outputPNGURL, outputBoundsJSONURL: outputBoundsJSONURL,
                allowDemoSeedWhenEmpty: allowDemoSeedWhenEmpty
            )
        }
    }

    private static func renderSnapshotInReaderScope(
        scene: HeadlessSnapshotScene,
        theme: ThemePreset,
        store: MarginWorkspaceStore,
        size: CGSize = CGSize(width: 1320, height: 840),
        scale: CGFloat = 2.0,
        outputPNGURL: URL,
        outputBoundsJSONURL: URL? = nil,
        allowDemoSeedWhenEmpty: Bool = false
    ) throws -> HeadlessSnapshotItemReport {
        ensureHeadlessProhibited()
        ensureBridgesRegistered()

        let priorPenBoxPinned = ReaderAnnotationSessionController.shared.isPenBoxPinnedVisible
        var transientCleanupDirs: [URL] = []
        defer {
            ReaderAnnotationSessionController.shared.isPenBoxPinnedVisible = priorPenBoxPinned
            for dir in transientCleanupDirs {
                try? FileManager.default.removeItem(at: dir)
            }
        }

        if allowDemoSeedWhenEmpty && scene != .libraryEmpty {
            seedRichDemoWorkspaceIfEmpty(into: store)
        }

        // Configure store state cleanly for the requested scene & theme
        store.theme = theme
        store.showingTrash = false
        store.libraryUtilitySection = nil
        store.isStudyXmindInspectorOpen = false
        store.selectedFolderID = nil
        store.selectedTag = nil
        store.librarySearchQuery = ""
        store.uiPresentationRequest = nil
        store.isOmniSearchPresented = false
        store.isShortcutHUDPresented = false
        store.isLeftDrawerOpen = false
        store.isResearchDrawerOpen = false
        store.readerDisplayMode = .continuous
        store.readerShowsProgress = true
        store.isReaderImmersive = false
        store.readerShowsAnnotations = true
        store.readerBrightness = 1.0
        store.recallMaskEnabled = false
        store.isDocumentLibrarySidebarOpen = false
        store.readerShowsDocumentTabs = true
        store.isStudyNavigatorOpen = false
        store.secondaryReferenceDocumentID = nil
        store.isCardInspectorOpen = false
        store.isResearchDrawerOpen = false
        store.editingNodeID = nil

        var hasProductionSurfaceOverlay = false
        var productionSurfaceLibraryMetadata: LibraryShelfMetadataSnapshot?
        let rootView: AnyView = try buildSceneView(
            scene: scene,
            store: store,
            size: size,
            transientCleanupDirs: &transientCleanupDirs,
            hasProductionSurfaceOverlay: &hasProductionSurfaceOverlay,
            productionSurfaceLibraryMetadata: &productionSurfaceLibraryMetadata
        )

        // Fixture imports and scene setup are complete before the real idle UI mounts.
        // Clear their transient feedback in both the store and the production toast center;
        // subsequent production errors remain observable during rendering.
        store.toastMessage = nil
        MarginToastCenter.shared.dismissAll()

        let palette = store.palette
        let targetAppearance = NSAppearance(named: palette.isDark ? .darkAqua : .aqua)

        // Create strictly offscreen non-activating window (NEVER ordered front/visible -> zero screen flash, zero focus steal)
        MarginHeadlessRuntime.enforceHeadlessHardLock()
        let offscreenRect = NSRect(x: -24000, y: -24000, width: size.width, height: size.height)
        let window = MarginHeadlessOffscreenWindow(
            contentRect: offscreenRect,
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.alphaValue = 0.0
        window.ignoresMouseEvents = true
        window.collectionBehavior = [.ignoresCycle, .transient, .stationary]
        window.isReleasedWhenClosed = false
        defer {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = false
        window.hasShadow = false
        window.isOpaque = true
        window.backgroundColor = palette.windowBackground.nsColor
        window.appearance = targetAppearance
        window.sharingType = .none
        // Full-size content snapshots use the requested outer frame, without adding
        // a titlebar-sized strip above the pixel canvas.
        window.setFrame(NSRect(x: -24_000, y: -24_000, width: size.width, height: size.height), display: false)

        let wrapped = rootView
            .frame(width: size.width, height: size.height)
            .environment(\.mn4WindowIsFullScreen, false)
            .environment(\.workspacePalette, palette)
            .preferredColorScheme(palette.isDark ? .dark : .light)

        let hostingView = NSHostingView(rootView: wrapped)
        hostingView.safeAreaRegions = []
        hostingView.frame = NSRect(origin: .zero, size: size)
        hostingView.appearance = targetAppearance
        hostingView.wantsLayer = true
        window.contentView = hostingView

        // Pump main RunLoop so SwiftUI GeometryReaders, async NSSplitView ratio settlement & floating HUDs converge
        hostingView.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.14))
        hostingView.layoutSubtreeIfNeeded()
        hostingView.displayIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.10))
        hostingView.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.08))
        hostingView.layoutSubtreeIfNeeded()
        hostingView.displayIfNeeded()

        var contentReadinessIssues: [String] = []
        if [.reviewDeck, .reviewCard, .reviewBack, .reviewFront, .reviewSourceCard, .libraryReviewSession].contains(scene) {
            // The production card publishes this native marker only after its current
            // asynchronous resources are ready. Require two settled geometry samples.
            let readinessDeadline = Date().addingTimeInterval(2.0)
            var previousFrame: [Double]?
            var isReady = false
            while Date() < readinessDeadline {
                let actualBounds = extractBoundingBoxes(from: hostingView, rootHeight: size.height)
                if let card = actualBounds.first(where: {
                    $0.identifier == "review.flashcardCard" && $0.width > 0 && $0.height > 0
                        && $0.x.isFinite && $0.y.isFinite && $0.width.isFinite && $0.height.isFinite
                }) {
                    let frame = [card.x, card.y, card.width, card.height]
                    if let previousFrame,
                       zip(previousFrame, frame).allSatisfy({ abs($0.0 - $0.1) <= 0.25 }) {
                        isReady = true
                        break
                    }
                    previousFrame = frame
                } else {
                    previousFrame = nil
                }
                RunLoop.main.run(until: Date().addingTimeInterval(0.025))
                hostingView.layoutSubtreeIfNeeded()
                hostingView.displayIfNeeded()
            }
            if !isReady {
                contentReadinessIssues.append("review_card_content_or_layout_not_ready")
            }
        }

        if scene.isDocumentReaderScene, let document = store.activeDocument, document.format == .epub {
            let deadline = Date().addingTimeInterval(3.0)
            var ready = false
            while Date() < deadline {
                let state = HeadlessEPUBReaderInspection.capture(in: hostingView, documentID: document.id)
                if HeadlessEPUBReaderInspection.issues(scene: scene, state: state).isEmpty {
                    ready = true
                    break
                }
                RunLoop.main.run(until: Date().addingTimeInterval(0.025))
                hostingView.layoutSubtreeIfNeeded()
                hostingView.displayIfNeeded()
            }
            if !ready { contentReadinessIssues.append("epub_content_or_layout_not_ready") }
        }

        let thumbnailDrawerScene: Bool = [.documentReaderThumbnails, .studyThumbnails,
            .documentReaderBookmarks, .studyBookmarks,
            .documentReaderAnnotations, .studyAnnotations].contains(scene)
        let thumbnailJumpScene = scene == .readerPageJumpPanel || scene == .readerSecondaryPageJumpPanel
        if thumbnailDrawerScene || thumbnailJumpScene {
            let document: MarginDocument? = scene == .readerSecondaryPageJumpPanel
                ? store.secondaryReferenceDocumentID.flatMap { store.database.getDocument(id: $0) }
                : store.activeDocument
            if let document {
                let deadline = Date().addingTimeInterval(4.0)
                var settledSamples = 0
                var ready = false
                while Date() < deadline {
                    let markers = extractBoundingBoxes(from: hostingView, rootHeight: size.height).filter {
                        ($0.identifier.hasPrefix("reader.thumbnail.ready.\(document.id).")
                            || $0.identifier.hasPrefix("reader.thumbnail.pending.\(document.id)."))
                        && $0.width > 1 && $0.height > 1
                        && $0.x < size.width && $0.y < size.height
                        && $0.x + $0.width > 0 && $0.y + $0.height > 0
                    }
                    let pages: [Int]
                    if thumbnailDrawerScene {
                        pages = Array(Set(markers.compactMap {
                            $0.identifier.split(separator: ".").last.flatMap { Int($0) }
                        }).filter { $0 >= 0 && $0 < max(1, document.pageCount) }.sorted().prefix(16))
                    } else {
                        let count = max(1, document.pageCount)
                        let current = document.id == store.activeDocument?.id ? store.activePageIndex : document.currentPage
                        let first = min(max(0, current - 2), max(0, count - 5))
                        pages = Array(first..<min(count, first + 5))
                    }
                    // Request every bounded visible key before checking readiness.
                    // A nil value is a production placeholder, never a finished thumbnail.
                    let images = pages.map {
                        ReaderPageThumbnailCache.shared.thumbnail(
                            for: document.filePath, pageIndex: $0, theme: store.theme,
                            preserveImageColors: store.darkModePreserveImageColors)
                    }
                    let bitmapsReady = !images.isEmpty && images.allSatisfy { $0 != nil }
                    let viewsReady = !thumbnailDrawerScene || (!markers.isEmpty
                        && markers.allSatisfy { $0.identifier.hasPrefix("reader.thumbnail.ready.") })
                    settledSamples = bitmapsReady && viewsReady ? settledSamples + 1 : 0
                    if settledSamples >= 2 {
                        ready = true
                        break
                    }
                    RunLoop.main.run(until: Date().addingTimeInterval(0.025))
                    hostingView.layoutSubtreeIfNeeded()
                    hostingView.displayIfNeeded()
                }
                if !ready { contentReadinessIssues.append("visible_thumbnail_bitmaps_or_views_not_ready") }
            } else {
                contentReadinessIssues.append("thumbnail_document_not_available")
            }
        }

        if scene == .documentReaderProgressPreview || scene == .documentReaderEPUBProgressPreview {
            func progressSlider(in view: NSView) -> NSSlider? {
                if let slider = view as? NSSlider,
                   slider.identifier?.rawValue == "reader.progress.slider" { return slider }
                return view.subviews.lazy.compactMap { progressSlider(in: $0) }.first
            }
            if let slider = progressSlider(in: hostingView), slider.isEnabled {
                let localPoint = NSPoint(x: 7.5 + max(1, slider.bounds.width - 15) * 0.63,
                                         y: slider.bounds.midY)
                let windowPoint = slider.convert(localPoint, to: nil)
                if let event = NSEvent.mouseEvent(with: .mouseMoved, location: windowPoint,
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                    clickCount: 0, pressure: 0) {
                    slider.mouseMoved(with: event)
                    RunLoop.main.run(until: Date().addingTimeInterval(0.7))
                    hostingView.layoutSubtreeIfNeeded()
                    hostingView.displayIfNeeded()
                    let actual = extractBoundingBoxes(from: hostingView, rootHeight: size.height)
                    if !actual.contains(where: { $0.identifier == "reader.progress.preview" && $0.width > 0 && $0.height > 0 }) {
                        contentReadinessIssues.append("progress_hover_preview_not_mounted")
                    }
                } else { contentReadinessIssues.append("progress_hover_event_creation_failed") }
            } else { contentReadinessIssues.append("progress_native_slider_missing_or_disabled") }
        }

        if scene == .studySplitLiveCode || scene == .mindmapLiveCode {
            // Switch the embedded Xmind workspace into Live Code mode via its production action bus.
            NotificationCenter.default.post(name: Notification.Name("AexusXmindAction"), object: "show-code")
            RunLoop.main.run(until: Date().addingTimeInterval(0.24))
            hostingView.layoutSubtreeIfNeeded()
            hostingView.displayIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.10))
            hostingView.layoutSubtreeIfNeeded()
            hostingView.displayIfNeeded()
        }

        if scene == .researchDrawer {
            // Allow the production dictionary/FTS worker to publish its settled state.
            RunLoop.main.run(until: Date().addingTimeInterval(1.25))
            hostingView.layoutSubtreeIfNeeded()
            hostingView.displayIfNeeded()
        }

        // Exercise the production review route -> review library transition.
        // The root view must replace the independent review host when navigation changes.
        if scene == .libraryReviewReturned {
            let sessionBounds = extractBoundingBoxes(from: hostingView, rootHeight: size.height)
            guard store.activeReviewDeckID != nil,
                  sessionBounds.contains(where: { $0.identifier == "review.workspaceTitleRail" }) else {
                throw NSError(domain: "HeadlessUISnapshotEngine", code: 3,
                    userInfo: [NSLocalizedDescriptionKey: "Review return scene did not mount the independent review workspace"])
            }
            store.openLibrary(section: .review)
            RunLoop.main.run(until: Date().addingTimeInterval(0.20))
            hostingView.layoutSubtreeIfNeeded()
            hostingView.displayIfNeeded()
        }

        let pixelW = max(1, Int(round(size.width * scale)))
        let pixelH = max(1, Int(round(size.height * scale)))

        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixelW,
            pixelsHigh: pixelH,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            throw NSError(domain: "HeadlessUISnapshotEngine", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to allocate 2x NSBitmapImageRep"])
        }
        rep.size = NSSize(width: size.width, height: size.height)

        // Pre-fill with scene-appropriate background (`libraryShelfBackground` for Home Shelf, `windowBackground` for Study)
        let canvasPrefillNSColor = scene.isLibraryScene ? palette.libraryShelfBackground.nsColor : palette.windowBackground.nsColor
        window.backgroundColor = canvasPrefillNSColor
        NSGraphicsContext.saveGraphicsState()
        if let ctx = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.current = ctx
            canvasPrefillNSColor.setFill()
            NSBezierPath(rect: NSRect(origin: .zero, size: size)).fill()
        }
        NSGraphicsContext.restoreGraphicsState()

        hostingView.cacheDisplay(in: hostingView.bounds, to: rep)

        // Synchronously rasterize visible PDFPages (bypassing async CATiledLayer in windowless cacheDisplay)
        // with exact 5-theme linear-sRGB paper filtering + excerpt highlights, then restore compact floating HUDs.
        renderSynchronousOffscreenPDFPages(
            in: hostingView,
            into: rep,
            scene: scene,
            store: store,
            canvasSize: size,
            scale: scale,
            theme: theme
        )

        compositeNativeReaderOverlays(in: hostingView, into: rep, canvasSize: size, scale: scale)

        // Mount each real production surface once, above the completed PDF raster.
        // Compositing it in the base tree lets the later PDF repair erase its controls.
        var overlayElements: [UIElementBoundingBox] = []
        let isExcerptOverlay = scene == .studyExcerptBar || scene == .studyExcerptPalette
            || scene == .documentReaderExcerptBar
        if hasProductionSurfaceOverlay || isExcerptOverlay
            || scene == .omniSearch || scene == .shortcutHUD || scene == .appearancePanel {
            let overlayContent: AnyView
            if hasProductionSurfaceOverlay {
                let resolved = HeadlessSnapshotSurfaces.resolvePresentation(
                    scene: scene,
                    in: hostingView,
                    store: store,
                    canvasSize: size
                )
                let surfaceContent: AnyView
                if scene == .documentReaderEPUBAppearance {
                    surfaceContent = AnyView(ThemeAppearancePopoverView(store: store, initiallyExpanded: true))
                } else {
                    surfaceContent = try HeadlessSnapshotSurfaces.content(
                        scene: scene,
                        store: store,
                        size: size,
                        resolvedAnchorRect: resolved.canvasLocalAnchor,
                        resolvedPaneSize: resolved.canvasPaneSize
                    )
                }
                let overlay = HeadlessSnapshotSurfaceOverlay(
                    store: store,
                    scene: scene,
                    presentation: resolved.presentation,
                    content: surfaceContent
                )
                if let metadata = productionSurfaceLibraryMetadata {
                    overlayContent = AnyView(overlay.environment(\.mn4LibraryMetadataSnapshot, metadata))
                } else {
                    overlayContent = AnyView(overlay)
                }
            } else {
                switch scene {
                case .omniSearch:
                    store.isOmniSearchPresented = true
                    overlayContent = AnyView(GlobalOmniSearchOverlayView(store: store))
                case .shortcutHUD:
                    store.isShortcutHUDPresented = true
                    overlayContent = AnyView(ShortcutCheatSheetHUDView(store: store))
                case .studyExcerptBar, .studyExcerptPalette, .documentReaderExcerptBar:
                    let resolved = try HeadlessSnapshotSelectionAnchor.resolve(in: hostingView, store: store)
                    let anchor = resolved.anchor
                    overlayElements.append(UIElementBoundingBox(
                        role: "pdfSelectionAnchor", identifier: "snapshot.excerptSelectionAnchor",
                        label: "Actual visible excerpt geometry converted through PDFKit",
                        x: Double(anchor.minX), y: Double(anchor.minY),
                        width: Double(anchor.width), height: Double(anchor.height)))
                    overlayContent = AnyView(ZStack(alignment: .topLeading) {
                        FloatingExcerptActionBar(
                            store: store, session: ReaderAnnotationSessionController.shared,
                            selection: resolved.selection, containerSize: size,
                            isWorkspaceRootOverlay: true,
                            initiallyExpandedPalette: scene == .studyExcerptPalette)
                    })
                default:
                    overlayContent = AnyView(ThemeAppearancePopoverView(store: store)
                        .padding(.top, MarginTokens.topToolbarHeight + 8)
                        .padding(.trailing, 24)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing))
                }
            }
            let overlayRoot = overlayContent
                .frame(width: size.width, height: size.height)
                .environment(\.mn4WindowIsFullScreen, false)
                .environment(\.workspacePalette, palette)
                .preferredColorScheme(palette.isDark ? .dark : .light)
            let overlayHost = NSHostingView(rootView: overlayRoot)
            overlayHost.safeAreaRegions = []
            overlayHost.frame = NSRect(origin: .zero, size: size)
            overlayHost.appearance = targetAppearance
            overlayHost.wantsLayer = true
            window.isOpaque = false
            window.backgroundColor = .clear
            window.contentView = overlayHost
            defer {
                window.isOpaque = true
                window.backgroundColor = canvasPrefillNSColor
                window.contentView = hostingView
            }
            overlayHost.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.14))
            overlayHost.layoutSubtreeIfNeeded()
            overlayHost.displayIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.10))
            overlayHost.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.08))
            overlayHost.layoutSubtreeIfNeeded()
            overlayHost.displayIfNeeded()
            guard let overlayRep = NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: pixelW,
                pixelsHigh: pixelH,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            ) else {
                throw NSError(domain: "HeadlessUISnapshotEngine", code: 8,
                    userInfo: [NSLocalizedDescriptionKey: "Failed to allocate the actual production overlay bitmap."])
            }
            if let ptr = overlayRep.bitmapData {
                memset(ptr, 0, overlayRep.bytesPerRow * overlayRep.pixelsHigh)
            }
            overlayRep.size = NSSize(width: size.width, height: size.height)
            overlayHost.cacheDisplay(in: overlayHost.bounds, to: overlayRep)
            guard let overlayCG = overlayRep.cgImage,
                  let outCtx = NSGraphicsContext(bitmapImageRep: rep)?.cgContext else {
                throw NSError(domain: "HeadlessUISnapshotEngine", code: 8,
                    userInfo: [NSLocalizedDescriptionKey: "Failed to composite the actual production overlay."])
            }
            outCtx.saveGState()
            outCtx.interpolationQuality = .high
            outCtx.draw(overlayCG, in: CGRect(origin: .zero, size: size))
            outCtx.restoreGState()
            let actualOverlayBounds = extractBoundingBoxes(from: overlayHost, rootHeight: size.height)
            overlayElements.append(contentsOf: actualOverlayBounds)
            if isExcerptOverlay {
                guard let hud = actualOverlayBounds.first(where: { $0.role.contains("MN4HeadlessHUDMirrorNSView") }) else {
                    throw NSError(domain: "HeadlessUISnapshotEngine", code: 9,
                        userInfo: [NSLocalizedDescriptionKey: "The real excerpt action bar did not mount a measurable HUD."])
                }
                overlayElements.append(UIElementBoundingBox(
                    role: hud.role, identifier: "snapshot.excerptActionBar", label: hud.label,
                    x: hud.x, y: hud.y, width: hud.width, height: hud.height))
            }
        }

        // Render AppKit's actual standard window buttons. The window stays un-ordered
        // and inactive; its native inactive appearance is intentionally preserved.
        let nativeControls = scene.includesWindowTrafficLights
            ? compositeNativeWindowControls(window: window, into: rep, canvasSize: size, scale: scale)
            : []

        // Extract actual view bounds; expected token regions remain separately labelled.
        var elements = extractBoundingBoxes(from: hostingView, rootHeight: size.height)
        elements.append(contentsOf: overlayElements)
        elements.insert(UIElementBoundingBox(role: "captureRoot", identifier: "snapshot.root",
            label: "Actual hosting view", x: Double(hostingView.bounds.minX), y: Double(hostingView.bounds.minY),
            width: Double(hostingView.bounds.width), height: Double(hostingView.bounds.height)), at: 0)
        elements.insert(contentsOf: nativeControls, at: 0)
        let keyRegions = inferKeyRegions(elements: elements, scene: scene, size: size)

        // Write PNG
        try FileManager.default.createDirectory(at: outputPNGURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let pngData = rep.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "HeadlessUISnapshotEngine", code: 2, userInfo: [NSLocalizedDescriptionKey: "Failed to encode PNG"])
        }
        try pngData.write(to: outputPNGURL, options: .atomic)

        let topLeftHex = sampleHex(in: rep, xPt: 4, yFromTopPt: 4, size: size)
        let sidebarHex = sampleHex(in: rep, xPt: 110, yFromTopPt: size.height * 0.55, size: size)
        let stageHex = sampleHex(in: rep, xPt: size.width * 0.72, yFromTopPt: size.height * 0.85, size: size)
        let nonUniform = computeNonUniformRatio(in: rep)
        var issues = validateSnapshotIssues(
            scene: scene,
            size: size,
            expectedPixelWidth: pixelW,
            expectedPixelHeight: pixelH,
            actualPixelWidth: rep.pixelsWide,
            actualPixelHeight: rep.pixelsHigh,
            nonUniformRatio: nonUniform,
            requiresPDFReader: store.activeDocument?.format == .pdf,
            requiresSecondPDF: (scene == .studyComparison || scene == .readerSecondaryPageJumpPanel) && store.documents.contains {
                $0.id == store.secondaryReferenceDocumentID && $0.format == .pdf
            },
            keyRegions: keyRegions,
            elements: elements,
            activeRoute: store.activeRoute,
            isMindMapVisible: store.isMindMapVisible
        )
        issues.append(contentsOf: contentReadinessIssues)
        let nativePDFViews = HeadlessNativeReaderInspection.capture(in: hostingView)
        let nativeEPUBView: HeadlessEPUBViewState?
        if let document = store.activeDocument, document.format == .epub {
            let epub = HeadlessEPUBReaderInspection.capture(in: hostingView, documentID: document.id)
            nativeEPUBView = epub
            if scene.isDocumentReaderScene {
                issues.append(contentsOf: HeadlessEPUBReaderInspection.issues(scene: scene, state: epub))
                issues.append(contentsOf: HeadlessEPUBReaderInspection.pixelIssues(
                    scene: scene, state: epub, bitmap: rep, pointSize: size))
            }
        } else {
            nativeEPUBView = nil
            if store.activeDocument?.format == .pdf {
                issues.append(contentsOf: HeadlessNativeReaderInspection.issues(
                    scene: scene, expectedMode: store.readerDisplayMode, states: nativePDFViews
                ))
            }
        }

        let paneAlignment = measurePaneAlignment(scene: scene, keyRegions: keyRegions)
        let report = HeadlessSnapshotItemReport(
            scene: scene.rawValue,
            theme: theme.rawValue,
            imagePath: outputPNGURL.path,
            boundsJSONPath: outputBoundsJSONURL?.path,
            pointWidth: Int(size.width),
            pointHeight: Int(size.height),
            pixelWidth: rep.pixelsWide,
            pixelHeight: rep.pixelsHigh,
            scaleFactor: Double(scale),
            topLeftSampleHex: topLeftHex,
            sidebarSampleHex: sidebarHex,
            stageSampleHex: stageHex,
            nonUniformPixelRatio: nonUniform,
            elementCount: elements.count,
            keyRegions: keyRegions,
            elements: elements,
            paneArrangement: paneAlignment?.arrangement,
            topDeltaPt: paneAlignment?.topDelta,
            leftDeltaPt: paneAlignment?.leftDelta,
            widthDeltaPt: paneAlignment?.widthDelta,
            issues: issues,
            activeRoute: store.activeRoute,
            isMindMapVisible: store.isMindMapVisible,
            activeDocumentID: store.activeDocument?.id,
            activeReviewDeckID: store.activeReviewDeckID,
            nativePDFViews: nativePDFViews,
            nativeEPUBView: nativeEPUBView
        )

        if let boundsURL = outputBoundsJSONURL {
            try FileManager.default.createDirectory(at: boundsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            let jsonData = try enc.encode(report)
            try jsonData.write(to: boundsURL, options: .atomic)
        }

        return report
    }

    // MARK: - Scene Configuration Builder

    private static func buildSceneView(
        scene: HeadlessSnapshotScene,
        store: MarginWorkspaceStore,
        size: CGSize,
        transientCleanupDirs: inout [URL],
        hasProductionSurfaceOverlay: inout Bool,
        productionSurfaceLibraryMetadata: inout LibraryShelfMetadataSnapshot?
    ) throws -> AnyView {
        switch scene {
        case .libraryDocs:
            store.openLibrary(section: .documents)
            store.libraryViewStyle = .grid
            return AnyView(MarginRootWindowView(store: store).environment(\.mn4LibraryMetadataSnapshot, try preparedLibraryMetadata(store: store)))

        case .libraryDocsList:
            store.openLibrary(section: .documents)
            store.libraryViewStyle = .list
            return AnyView(MarginRootWindowView(store: store).environment(\.mn4LibraryMetadataSnapshot, try preparedLibraryMetadata(store: store)))

        case .libraryFolder:
            store.openLibrary(section: .documents)
            store.libraryViewStyle = .grid
            store.selectedFolderID = store.folders.first?.id
            return AnyView(MarginRootWindowView(store: store).environment(\.mn4LibraryMetadataSnapshot, try preparedLibraryMetadata(store: store)))

        case .libraryStudySets:
            store.openLibrary(section: .studySets)
            store.libraryViewStyle = .grid
            return AnyView(MarginRootWindowView(store: store).environment(\.mn4LibraryMetadataSnapshot, try preparedLibraryMetadata(store: store)))

        case .libraryStudySetsList:
            store.openLibrary(section: .studySets)
            store.libraryViewStyle = .list
            return AnyView(MarginRootWindowView(store: store).environment(\.mn4LibraryMetadataSnapshot, try preparedLibraryMetadata(store: store)))

        case .libraryReview, .libraryReviewList, .libraryReviewSelected, .libraryReviewListSelected:
            store.openLibrary(section: .review)
            store.libraryViewStyle = (scene == .libraryReview || scene == .libraryReviewSelected) ? .grid : .list
            store.selectedStudySetIDs = []
            if scene == .libraryReviewSelected || scene == .libraryReviewListSelected,
               let first = store.studySets.first(where: { !$0.isTrashed }) {
                store.selectedStudySetIDs = [first.id]
            }
            return AnyView(MarginRootWindowView(store: store).environment(\.mn4LibraryMetadataSnapshot, try preparedLibraryMetadata(store: store)))

        case .libraryReviewSession, .libraryReviewReturned:
            store.openLibrary(section: .review)
            store.libraryViewStyle = .grid
            store.selectedStudySetIDs = []
            try activatePrimaryReviewDeck(in: store)
            store.database.setSetting(#"{"tab":"dueStage","isBackRevealed":true,"rightDrawer":"closed"}"#, forKey: "review.ui.command")
            return AnyView(MarginRootWindowView(store: store)
                .environment(\.mn4LibraryMetadataSnapshot, try preparedLibraryMetadata(store: store)))

        case .libraryEmpty:
            let emptyDir = URL(fileURLWithPath: NSTemporaryDirectory())
                .appendingPathComponent("aexus_empty_snap_\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: emptyDir, withIntermediateDirectories: true)
            transientCleanupDirs.append(emptyDir)
            let emptyDB = try MarginDatabase(path: emptyDir.appendingPathComponent("empty.sqlite").path)
            let emptyStore = MarginWorkspaceStore(
                database: emptyDB,
                indexingScope: MarginDocumentIndexingScope(executionPolicy: .synchronous),
                preferencePersistencePolicy: .synchronous
            )
            emptyStore.theme = store.theme
            store.openLibrary(section: .documents)
            emptyStore.openLibrary(section: .documents)
            emptyStore.libraryViewStyle = .grid
            return AnyView(MarginRootWindowView(store: emptyStore)
                .environment(\.mn4LibraryMetadataSnapshot, try preparedLibraryMetadata(store: emptyStore)))

        case .libraryBackup:
            store.openLibrary(section: .documents)
            store.showingTrash = false
            store.libraryUtilitySection = .backups
            return AnyView(MarginRootWindowView(store: store)
                .environment(\.mn4LibraryMetadataSnapshot, try preparedLibraryMetadata(store: store)))

        case .libraryVersions:
            store.openLibrary(section: .documents)
            store.showingTrash = false
            store.libraryUtilitySection = .versions
            return AnyView(MarginRootWindowView(store: store)
                .environment(\.mn4LibraryMetadataSnapshot, try preparedLibraryMetadata(store: store)))

        case .libraryTrash:
            store.openLibrary(section: .documents)
            store.libraryUtilitySection = nil
            store.showingTrash = true
            return AnyView(MarginRootWindowView(store: store)
                .environment(\.mn4LibraryMetadataSnapshot, try preparedLibraryMetadata(store: store)))

        case .documentReaderEPUB, .documentReaderEPUBPaged, .documentReaderEPUBTwoPage, .documentReaderEPUBAppearance,
             .documentReaderEPUBImmersive, .documentReaderEPUBImmersiveWriting,
             .documentReaderEPUBImmersiveRecall, .documentReaderEPUBProgressPreview:
            guard let document = store.documents.first(where: { !$0.isTrashed && $0.format == .epub }) else {
                throw NSError(domain: "HeadlessUISnapshotEngine", code: 8, userInfo: [
                    NSLocalizedDescriptionKey: "EPUB reader snapshot requires an actual EPUB. Supply an EPUB database or --demo."
                ])
            }
            store.openLibrary(section: .documents)
            store.openDocument(document)
            store.isLeftDrawerOpen = true
            store.isResearchDrawerOpen = false
            store.readerToolMode = .selectText
            store.isReaderImmersive = scene.isImmersiveReaderScene
            if scene == .documentReaderEPUBImmersiveWriting {
                store.readerToolMode = .pen
                ReaderAnnotationSessionController.shared.isPenBoxPinnedVisible = true
            } else if scene == .documentReaderEPUBImmersiveRecall {
                store.readerToolMode = .hand
                store.recallMaskEnabled = true
            }
            store.readerDisplayMode = scene == .documentReaderEPUBTwoPage ? .twoPage
                : scene == .documentReaderEPUBPaged ? .singlePage : .continuous
            if scene == .documentReaderEPUBAppearance {
                hasProductionSurfaceOverlay = true
            }
            return AnyView(MarginRootWindowView(store: store))

        case .documentReader, .documentReaderProgressPreview:
            try activatePrimaryDocument(in: store)
            // Match a fresh production store: contents and progress are visible;
            // the optional research browser mounts only when requested.
            store.isLeftDrawerOpen = true
            store.isResearchDrawerOpen = false
            return AnyView(MarginRootWindowView(store: store))

        case .documentReaderResearch:
            try activatePrimaryDocument(in: store)
            store.isResearchDrawerOpen = true
            return AnyView(MarginRootWindowView(store: store))

        case .documentReaderLibrary, .documentReaderTabsHidden, .documentReaderDimmed,
             .documentReaderAnnotationsHidden, .documentReaderAnnotationsVisible, .documentReaderProgressHidden:
            try activatePrimaryDocument(in: store)
            if scene == .documentReaderLibrary { store.isDocumentLibrarySidebarOpen = true }
            if scene == .documentReaderTabsHidden { store.readerShowsDocumentTabs = false }
            if scene == .documentReaderDimmed { store.readerBrightness = 0.55 }
            if scene == .documentReaderProgressHidden { store.readerShowsProgress = false }
            if scene == .documentReaderAnnotationsHidden || scene == .documentReaderAnnotationsVisible {
                try HeadlessAnnotationFixture.prepare(in: store)
                store.readerShowsAnnotations = scene == .documentReaderAnnotationsVisible
            }
            return AnyView(MarginRootWindowView(store: store))

        case .studyNavigator:
            try activatePrimaryStudySet(in: store, viewMode: .splitDocAndMindMap, split: .leftMapRightDoc)
            store.isStudyNavigatorOpen = true
            return AnyView(MarginRootWindowView(store: store))

        case .documentReaderHorizontal, .documentReaderTwoPage:
            try activatePrimaryDocument(in: store)
            store.readerDisplayMode = scene == .documentReaderTwoPage ? .twoPage : .singlePage
            return AnyView(MarginRootWindowView(store: store))

        case .documentReaderImmersive, .documentReaderImmersiveWriting, .documentReaderImmersiveRecall:
            try activatePrimaryDocument(in: store)
            store.isReaderImmersive = true
            if scene == .documentReaderImmersiveWriting {
                store.readerToolMode = .pen
                ReaderAnnotationSessionController.shared.isPenBoxPinnedVisible = true
            } else if scene == .documentReaderImmersiveRecall {
                store.readerToolMode = .hand
                store.recallMaskEnabled = true
            }
            return AnyView(MarginRootWindowView(store: store))

        case .documentReaderExcerptBar:
            try activatePrimaryDocument(in: store)
            guard let document = store.activeDocument,
                  let excerpt = store.excerpts.first(where: { excerpt in
                      excerpt.studySetID.isEmpty && excerpt.documentID == document.id
                          && excerpt.pageIndex >= 0 && excerpt.pageIndex < max(1, document.pageCount)
                          && excerpt.rects.contains(where: {
                              $0.x.isFinite && $0.y.isFinite && $0.width.isFinite && $0.height.isFinite
                                  && $0.width > 0 && $0.height > 0
                          })
                  }) else {
                throw NSError(domain: "HeadlessUISnapshotEngine", code: 9, userInfo: [
                    NSLocalizedDescriptionKey: "Document excerpt bar requires a document-owned PDF excerpt with page geometry. Supply a populated database or --demo."
                ])
            }
            store.jumpToPDFSource(ofExcerpt: excerpt)
            return AnyView(MarginRootWindowView(store: store))

        case .documentReaderDrawer, .documentReaderThumbnails,
             .documentReaderBookmarks, .documentReaderExcerpts, .documentReaderAnnotations:
            try activatePrimaryDocument(in: store)
            store.isLeftDrawerOpen = true
            store.activeDrawerTab = scene == .documentReaderThumbnails ? .thumbnails
                : scene == .documentReaderBookmarks ? .bookmarks
                : scene == .documentReaderExcerpts ? .excerpts
                : scene == .documentReaderAnnotations ? .annotations : .toc
            if scene == .documentReaderAnnotations { try HeadlessAnnotationFixture.prepare(in: store) }
            return AnyView(MarginRootWindowView(store: store))

        case .studySplit, .studySplitInspector, .studySplitLiveCode:
            try activatePrimaryStudySet(in: store, viewMode: .splitDocAndMindMap, split: .leftMapRightDoc)
            store.readerToolMode = .selectText
            store.isStudyXmindInspectorOpen = (scene == .studySplitInspector)
            return AnyView(MarginRootWindowView(store: store))

        case .mindmapLiveCode:
            try activatePrimaryStudySet(in: store, viewMode: .mindMapOnly, split: .leftMapRightDoc)
            store.readerToolMode = .selectText
            store.isStudyXmindInspectorOpen = false
            return AnyView(MarginRootWindowView(store: store))

        case .studySplitDocLeft, .studySplitDocTop, .studySplitMapTop:
            let orientation: SplitOrientation = scene == .studySplitDocLeft ? .leftDocRightMap
                : scene == .studySplitDocTop ? .topDocBottomMap : .topMapBottomDoc
            try activatePrimaryStudySet(in: store, viewMode: .splitDocAndMindMap, split: orientation)
            return AnyView(MarginRootWindowView(store: store))

        case .studyComparison:
            try activatePrimaryStudySet(in: store, viewMode: .docOnly, split: .leftDocRightMap)
            store.secondaryReferenceDocumentID = store.mountedDocuments.first {
                $0.id != store.activeDocument?.id
            }?.id
            return AnyView(MarginRootWindowView(store: store))

        case .researchDrawer:
            try activatePrimaryStudySet(in: store, viewMode: .splitDocAndMindMap, split: .leftMapRightDoc)
            store.isResearchDrawerOpen = true
            store.focusedNodeID = store.nodes.first?.id
            return AnyView(MarginRootWindowView(store: store))

        case .shortcutHUD, .appearancePanel:
            try activatePrimaryStudySet(in: store, viewMode: .splitDocAndMindMap, split: .leftMapRightDoc)
            return AnyView(MarginRootWindowView(store: store))

        case .studyExcerptBar, .studyExcerptPalette:
            try activatePrimaryStudySet(in: store, viewMode: .splitDocAndMindMap, split: .leftMapRightDoc)
            store.readerToolMode = .selectText
            // The bar is mounted only after PDFKit has supplied real selection geometry.
            return AnyView(MarginRootWindowView(store: store))

        case .studyPenBox, .studyPenBoxLeft:
            try activatePrimaryStudySet(in: store, viewMode: .splitDocAndMindMap, split: .leftMapRightDoc)
            ReaderAnnotationSessionController.shared.isPenBoxPinnedVisible = true
            store.readerToolMode = .pen
            return AnyView(MarginRootWindowView(store: store))

        case .mindmapDetail:
            try activatePrimaryStudySet(in: store, viewMode: .mindMapOnly, split: .leftMapRightDoc)
            if let targetNode = store.nodes.first(where: { $0.parentID != nil }) ?? store.nodes.first {
                store.selectedNodeIDs = [targetNode.id]
                store.focusedNodeID = targetNode.id
            }
            return AnyView(MarginRootWindowView(store: store))

        case .outline:
            try activatePrimaryStudySet(in: store, viewMode: .splitDocAndOutline, split: .leftDocRightMap)
            if let targetNode = store.nodes.first(where: { $0.parentID != nil }) {
                store.selectedNodeIDs = [targetNode.id]
                store.focusedNodeID = targetNode.id
            }
            return AnyView(MarginRootWindowView(store: store))

        case .cardEditor:
            try activatePrimaryStudySet(in: store, viewMode: .splitDocAndMindMap, split: .leftMapRightDoc)
            if let targetNode = store.nodes.first(where: { !$0.bodyText.isEmpty }) ?? store.nodes.first {
                store.selectedNodeIDs = [targetNode.id]
                store.focusedNodeID = targetNode.id
                store.editingNodeID = targetNode.id
                store.isCardInspectorOpen = true
            }
            return AnyView(MarginRootWindowView(store: store))

        case .reviewDeck, .reviewCard, .reviewBack, .reviewFront, .reviewSourceCard:
            try activatePrimaryReviewDeck(in: store)
            let reviewCommand: String
            switch scene {
            case .reviewSourceCard:
                reviewCommand = #"{"tab":"dueStage","isBackRevealed":true,"rightDrawer":"card"}"#
            case .reviewCard:
                reviewCommand = #"{"tab":"dueStage","isBackRevealed":true,"rightDrawer":"pdf"}"#
            case .reviewBack:
                reviewCommand = #"{"tab":"dueStage","isBackRevealed":true,"rightDrawer":"closed"}"#
            default:
                reviewCommand = #"{"tab":"dueStage","isBackRevealed":false,"rightDrawer":"closed"}"#
            }
            store.database.setSetting(reviewCommand, forKey: "review.ui.command")
            return AnyView(MarginRootWindowView(store: store))

        case .studyDrawer, .studyThumbnails, .studyBookmarks, .studyExcerpts, .studyAnnotations:
            try activatePrimaryStudySet(in: store, viewMode: .splitDocAndMindMap, split: .leftMapRightDoc)
            store.isLeftDrawerOpen = true
            store.activeDrawerTab = scene == .studyThumbnails ? .thumbnails
                : scene == .studyBookmarks ? .bookmarks : scene == .studyExcerpts ? .excerpts
                : scene == .studyAnnotations ? .annotations : .toc
            if scene == .studyAnnotations { try HeadlessAnnotationFixture.prepare(in: store) }
            store.readerToolMode = .selectText
            return AnyView(MarginRootWindowView(store: store))

        case .omniSearch:
            try activatePrimaryStudySet(in: store, viewMode: .splitDocAndMindMap, split: .leftMapRightDoc)
            store.omniSearchQuery = "主动"
            store.isOmniSearchPresented = false
            return AnyView(MarginRootWindowView(store: store))

        case .reviewStats:
            try activatePrimaryReviewDeck(in: store)
            store.database.setSetting(#"{"tab":"statsHeatmap","rightDrawer":"closed"}"#, forKey: "review.ui.command")
            return AnyView(MarginRootWindowView(store: store))

        default:
            if scene.isDocumentReaderScene {
                try activatePrimaryDocument(in: store)
            } else if scene.isLibraryScene {
                let studySetLibraryScenes: Set<HeadlessSnapshotScene> = [
                    .libraryStudySetInfo, .libraryRenameStudySet, .libraryEditStudySetTags,
                    .libraryEditStudySetTagsBatch, .libraryMoveStudySets, .libraryFilterStudySets
                ]
                let section: WorkspaceMode = scene == .libraryReviewOptionsPanel ? .review
                    : studySetLibraryScenes.contains(scene) ? .studySets : .documents
                store.openLibrary(section: section)
                store.libraryViewStyle = .grid
            } else if scene.rawValue.hasPrefix("reader-") {
                try activatePrimaryStudySet(in: store, viewMode: .splitDocAndMindMap, split: .leftMapRightDoc)
                store.readerToolMode = .pen
                if scene == .readerSecondaryPageJumpPanel {
                    let candidates = store.mountedDocuments + store.documents
                    store.secondaryReferenceDocumentID = candidates.first {
                        !$0.isTrashed && $0.id != store.activeDocument?.id
                    }?.id
                }
            } else if [.appearanceExpandedPanel, .workspaceSplitLayoutPanel, .studyQuickManagePanel,
                       .studyAttachDocumentsPanel, .pageJumpPanel, .documentListPanel].contains(scene) {
                try activatePrimaryStudySet(in: store, viewMode: .splitDocAndMindMap, split: .leftMapRightDoc)
            } else if scene.rawValue.hasPrefix("card-") {
                try activatePrimaryStudySet(in: store, viewMode: .splitDocAndMindMap, split: .leftMapRightDoc)
                if let targetNode = store.nodes.first(where: { !$0.comments.isEmpty })
                    ?? store.nodes.first(where: { !$0.bodyText.isEmpty })
                    ?? store.nodes.first {
                    store.selectedNodeIDs = [targetNode.id]
                    store.focusedNodeID = targetNode.id
                    store.editingNodeID = targetNode.id
                    store.isCardInspectorOpen = true
                }
            } else if scene.rawValue.hasPrefix("outline-") {
                try activatePrimaryStudySet(in: store, viewMode: .splitDocAndOutline, split: .leftDocRightMap)
            } else if scene.rawValue.hasPrefix("mindmap-") {
                try activatePrimaryStudySet(in: store, viewMode: .mindMapOnly, split: .leftMapRightDoc)
                if scene == .mindmapNodeEditor,
                   let targetNode = store.nodes.first(where: { $0.parentID != nil }) ?? store.nodes.first {
                    store.selectedNodeIDs = [targetNode.id]
                    store.focusedNodeID = targetNode.id
                }
            } else {
                try activatePrimaryReviewDeck(in: store)
                store.database.setSetting(#"{"tab":"deckHome","rightDrawer":"closed"}"#, forKey: "review.ui.command")
            }
            // Validate required production surface records up front before rendering the base window.
            _ = try HeadlessSnapshotSurfaces.content(scene: scene, store: store, size: size)
            hasProductionSurfaceOverlay = true
            if scene.isLibraryScene {
                let metadata = try preparedLibraryMetadata(store: store)
                productionSurfaceLibraryMetadata = metadata
                return AnyView(MarginRootWindowView(store: store).environment(\.mn4LibraryMetadataSnapshot, metadata))
            }
            return AnyView(MarginRootWindowView(store: store))
        }
    }

    private static func preparedLibraryMetadata(store: MarginWorkspaceStore) throws -> LibraryShelfMetadataSnapshot {
        guard let metadata = LibraryShelfMetadataSnapshot.load(studySets: store.studySets, database: store.database) else {
            throw NSError(domain: "HeadlessUISnapshotEngine", code: 7, userInfo: [
                NSLocalizedDescriptionKey: "Library metadata preparation was cancelled; refusing an unseeded capture."
            ])
        }
        return metadata
    }

    private static func activatePrimaryDocument(in store: MarginWorkspaceStore) throws {
        let documents = store.documents.filter { !$0.isTrashed }
        let preferredDocument = documents.first {
            $0.format == .pdf && !store.database.listDocumentExcerpts(documentID: $0.id).isEmpty
        } ?? documents.first { $0.format == .pdf } ?? documents.first
        guard let document = preferredDocument else {
            throw NSError(domain: "HeadlessUISnapshotEngine", code: 8, userInfo: [
                NSLocalizedDescriptionKey: "Document reader scene requires an existing document. Supply a populated database or --demo."
            ])
        }
        store.openLibrary(section: .documents)
        store.openDocument(document)
        guard store.activeRoute == .documentReader(documentID: document.id),
              store.activeDocument?.id == document.id,
              store.activeStudySet == nil, !store.isMindMapVisible else {
            throw NSError(domain: "HeadlessUISnapshotEngine", code: 9, userInfo: [
                NSLocalizedDescriptionKey: "Document reader activation did not produce an independent document route."
            ])
        }
        store.readerToolMode = .selectText
    }

    private static func activatePrimaryReviewDeck(in store: MarginWorkspaceStore) throws {
        let preferredDeck = store.studySets.first { !$0.isTrashed && $0.title.contains("主动精读与认知重构") }
            ?? store.studySets.first { !$0.isTrashed }
        guard let deck = preferredDeck else {
            throw NSError(domain: "HeadlessUISnapshotEngine", code: 10, userInfo: [
                NSLocalizedDescriptionKey: "Review scene requires an existing deck. Supply a populated database or --demo."
            ])
        }
        if store.database.listFlashcards(studySetID: deck.id).isEmpty {
            _ = try FlashcardDeckGenerator.generateDeck(
                options: DeckGenerationOptions(studySetID: deck.id),
                in: store.database
            )
            store.reloadAll()
        }
        store.openReviewDeck(deckID: deck.id)
        guard store.activeRoute == .reviewDeck(deckID: deck.id),
              store.activeReviewDeckID == deck.id, !store.isMindMapVisible else {
            throw NSError(domain: "HeadlessUISnapshotEngine", code: 11, userInfo: [
                NSLocalizedDescriptionKey: "Review activation did not produce an independent review route."
            ])
        }
    }

    private static func activatePrimaryStudySet(
        in store: MarginWorkspaceStore,
        viewMode: StudyViewMode,
        split: SplitOrientation
    ) throws {
        store.readerToolMode = .selectText
        store.isLeftDrawerOpen = false
        store.isResearchDrawerOpen = false
        store.isShortcutHUDPresented = false
        store.isOmniSearchPresented = false
        store.secondaryReferenceDocumentID = nil
        store.isCardInspectorOpen = false
        store.editingNodeID = nil
        store.selectedNodeIDs = []
        store.focusedNodeID = nil
        let preferredSS = store.studySets.first(where: { !$0.isTrashed && $0.title.contains("主动精读与认知重构") })
            ?? store.studySets.first(where: { !$0.isTrashed })
        guard let targetSS = preferredSS else {
            throw NSError(domain: "HeadlessUISnapshotEngine", code: 12, userInfo: [
                NSLocalizedDescriptionKey: "Study scene requires an existing study set. Supply a populated database or --demo."
            ])
        }
        store.openStudySet(targetSS)
        guard store.activeRoute == .studySet(studySetID: targetSS.id),
              store.activeStudySet?.id == targetSS.id else {
            throw NSError(domain: "HeadlessUISnapshotEngine", code: 13, userInfo: [
                NSLocalizedDescriptionKey: "Study activation did not produce the requested study route."
            ])
        }
        store.updateActiveStudySet { ss in
            ss.viewMode = viewMode
            ss.splitOrientation = split
            ss.splitRatio = 0.54
        }
    }

    // MARK: - Synchronous Offscreen PDF Vector Rasterizer + Traffic Lights Overlay

    private static func renderSynchronousOffscreenPDFPages(
        in rootView: NSView,
        into rep: NSBitmapImageRep,
        scene: HeadlessSnapshotScene,
        store: MarginWorkspaceStore,
        canvasSize: CGSize,
        scale: CGFloat,
        theme: ThemePreset
    ) {
        var pdfViews: [PDFView] = []
        var epubTextViews: [MarginReaderSelectableTextView] = []
        func collectPDFViews(_ v: NSView) {
            guard !v.isHidden && v.alphaValue > 0.01 else { return }
            if let pv = v as? PDFView {
                pdfViews.append(pv)
                return
            }
            if let text = v as? MarginReaderSelectableTextView,
               text.readerDocumentID == store.activeDocument?.id,
               text.identifier?.rawValue.hasPrefix("reader.epub.") == true {
                epubTextViews.append(text)
            }
            for sub in v.subviews { collectPDFViews(sub) }
        }
        collectPDFViews(rootView)
        guard !pdfViews.isEmpty || !epubTextViews.isEmpty, let outCtx = NSGraphicsContext(bitmapImageRep: rep)?.cgContext else { return }

        let palette = MarginTokens.palette(for: theme)
        let srgb = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

        for pv in pdfViews {
            guard let doc = pv.document, doc.pageCount > 0 else { continue }
            let pvRectInRoot = pv.convert(pv.bounds, to: rootView).intersection(rootView.bounds)
            guard pvRectInRoot.width > 40, pvRectInRoot.height > 40 else { continue }

            func drawingRect(_ rootRect: CGRect) -> CGRect {
                CGRect(x: rootRect.minX,
                       y: rootView.isFlipped ? canvasSize.height - rootRect.maxY : rootRect.minY,
                       width: rootRect.width, height: rootRect.height)
            }
            let pvDrawRect = drawingRect(pvRectInRoot)
            let visible = pv.visiblePages
            let pages = visible.isEmpty ? [pv.currentPage ?? doc.page(at: 0)].compactMap { $0 } : visible
            // The PDFKit view supplies all page positions, including continuous and
            // two-page layouts. Repaint only that viewport, without decorative borders.
            outCtx.saveGState()
            outCtx.clip(to: pvDrawRect)
            outCtx.setFillColor(palette.readerBackdrop.cgColor)
            outCtx.fill(pvDrawRect)
            var drawnPageRects: [CGRect] = []
            for page in pages {
                let mediaBox = page.bounds(for: pv.displayBox)
                let pageInRoot = pv.convert(pv.convert(mediaBox, from: page), to: rootView)
                let pageDrawRect = drawingRect(pageInRoot)
                guard pageDrawRect.width > 0, pageDrawRect.height > 0,
                      pageDrawRect.intersects(pvDrawRect) else { continue }
                drawnPageRects.append(pageDrawRect)
                let pxW = max(32, min(4096, Int(round(pageDrawRect.width * scale))))
                let pxH = max(32, min(4096, Int(round(pageDrawRect.height * scale))))
                guard let pageCtx = CGContext(data: nil, width: pxW, height: pxH,
                    bitsPerComponent: 8, bytesPerRow: 0, space: srgb,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { continue }
                let rasterRect = CGRect(x: 0, y: 0, width: pxW, height: pxH)
                pageCtx.setFillColor(MarginTokens.onAccentForeground.cgColor)
                pageCtx.fill(rasterRect)
                // The raw CGPDFPage retains the file's original boxes after PDFKit
                // setBounds. Derive the transform from the actual view so crop,
                // rotation and note margins never stretch the original content.
                func bitmapPoint(_ point: CGPoint) -> CGPoint {
                    let rootPoint = pv.convert(pv.convert(point, from: page), to: rootView)
                    let drawY = rootView.isFlipped ? canvasSize.height - rootPoint.y : rootPoint.y
                    return CGPoint(x: (rootPoint.x - pageDrawRect.minX) * CGFloat(pxW) / pageDrawRect.width,
                                   y: (drawY - pageDrawRect.minY) * CGFloat(pxH) / pageDrawRect.height)
                }
                let p0 = bitmapPoint(.zero)
                let px = bitmapPoint(CGPoint(x: 1, y: 0))
                let py = bitmapPoint(CGPoint(x: 0, y: 1))
                let pageTransform = CGAffineTransform(
                    a: px.x - p0.x, b: px.y - p0.y,
                    c: py.x - p0.x, d: py.y - p0.y, tx: p0.x, ty: p0.y)
                pageCtx.saveGState()
                pageCtx.concatenate(pageTransform)
                // PDFPage.draw supplies its own display-box rotation/translation.
                // Cancel that transform once so the observed PDFView transform is
                // authoritative, while PDFKit draws embedded annotations and pages
                // without a raw CGPDFPage through the same native path.
                pageCtx.concatenate(page.transform(for: pv.displayBox).inverted())
                PDFThemeFilterPipeline.withBypassedPageTheme {
                    page.draw(with: pv.displayBox, to: pageCtx)
                }
                pageCtx.restoreGState()
                guard let rawCG = pageCtx.makeImage() else { continue }
                let finalCG = theme == .lightWhite ? rawCG : PDFThemeFilterPipeline.filteredCGImage(
                    rawCG, for: theme, preserveImageColors: store.darkModePreserveImageColors)
                PDFThemeFilterPipeline.drawPaperSheetShadow(in: outCtx, rect: pageDrawRect, theme: theme)
                outCtx.interpolationQuality = .high
                outCtx.draw(finalCG, in: pageDrawRect)
                PDFThemeFilterPipeline.drawPaperSheetHairline(in: outCtx, rect: pageDrawRect, theme: theme)
                // Match production: filtered paper is dimmed before annotations.
                let brightness = store.readerBrightness.isFinite ? min(1, max(0.25, store.readerBrightness)) : 1
                if brightness < 1 {
                    outCtx.saveGState()
                    outCtx.setFillColor(CGColor(gray: 0, alpha: 1 - brightness))
                    outCtx.fill(pageDrawRect)
                    outCtx.restoreGState()
                }
                // Replay the real page-post hook after paper filtering and dimming.
                // Its external-overlay guard avoids duplicate excerpt/ink painting.
                if let postCtx = CGContext(data: nil, width: pxW, height: pxH,
                    bitsPerComponent: 8, bytesPerRow: 0, space: srgb,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
                    // PDFView.drawPagePost receives view-space coordinates, unlike
                    // raw page drawing. The production override owns page→view.
                    func postPoint(_ point: CGPoint) -> CGPoint {
                        let rootPoint = pv.convert(point, to: rootView)
                        let y = rootView.isFlipped ? canvasSize.height - rootPoint.y : rootPoint.y
                        return CGPoint(x: (rootPoint.x - pageDrawRect.minX) * CGFloat(pxW) / pageDrawRect.width,
                                       y: (y - pageDrawRect.minY) * CGFloat(pxH) / pageDrawRect.height)
                    }
                    let v0 = postPoint(.zero), vx = postPoint(CGPoint(x: 1, y: 0)), vy = postPoint(CGPoint(x: 0, y: 1))
                    postCtx.concatenate(CGAffineTransform(a: vx.x - v0.x, b: vx.y - v0.y,
                        c: vy.x - v0.x, d: vy.y - v0.y, tx: v0.x, ty: v0.y))
                    NSGraphicsContext.saveGraphicsState()
                    NSGraphicsContext.current = NSGraphicsContext(cgContext: postCtx, flipped: false)
                    pv.drawPagePost(page, to: postCtx)
                    NSGraphicsContext.restoreGraphicsState()
                    if let postImage = postCtx.makeImage() { outCtx.draw(postImage, in: pageDrawRect) }
                }
            }
            // Match live PDFSpreadSpineOverlayNSView: draw subtle 1pt center spine seam between adjacent two-up pages.
            if (pv.displayMode == .twoUp || pv.displayMode == .twoUpContinuous), drawnPageRects.count >= 2 {
                let seamColor = CGColor(
                    colorSpace: srgb,
                    components: palette.isDark ? [1.0, 1.0, 1.0, 0.16] : [0.0, 0.0, 0.0, 0.14]
                )
                if let seamColor {
                    outCtx.setFillColor(seamColor)
                    for i in 0..<drawnPageRects.count {
                        for j in (i + 1)..<drawnPageRects.count {
                            let a = drawnPageRects[i]
                            let b = drawnPageRects[j]
                            let left = a.minX <= b.minX ? a : b
                            let right = a.minX <= b.minX ? b : a
                            let overlapMinY = max(left.minY, right.minY)
                            let overlapMaxY = min(left.maxY, right.maxY)
                            let gap = right.minX - left.maxX
                            guard overlapMaxY - overlapMinY > 20, gap >= -4, gap <= 32 else { continue }
                            let seamX = round((left.maxX + right.minX) * 0.5) - 0.5
                            outCtx.fill(CGRect(x: seamX, y: overlapMinY, width: 1.0, height: overlapMaxY - overlapMinY))
                        }
                    }
                }
            }
            outCtx.restoreGState()
        }

        // AppKit may omit native text beneath material overlays in an offscreen
        // hosting-view cache. Replay the actual mounted text view, without parsing,
        // retypesetting, or predicting its page geometry.
        var epubViewportRects: [CGRect] = []
        var filledScrollViews: Set<ObjectIdentifier> = []
        var compositedSpreadScrollViews: Set<ObjectIdentifier> = []
        for textView in epubTextViews {
            var local = textView.visibleRect.intersection(textView.bounds)
            let scroll = textView.enclosingScrollView
            let viewport = scroll.map { $0.convert($0.bounds, to: rootView).intersection(rootView.bounds) }
                ?? textView.convert(textView.bounds, to: rootView).intersection(rootView.bounds)
            guard viewport.width > 0, viewport.height > 0 else { continue }
            epubViewportRects.append(viewport)
            func outputRect(_ rect: CGRect) -> CGRect {
                CGRect(x: rect.minX, y: rootView.isFlipped ? canvasSize.height - rect.maxY : rect.minY,
                       width: rect.width, height: rect.height)
            }
            if let scroll, filledScrollViews.insert(ObjectIdentifier(scroll)).inserted {
                outCtx.setFillColor(scroll.backgroundColor.cgColor)
                outCtx.fill(outputRect(viewport))
                // Replay the scroll view's document container (e.g. `EPUBSpreadCanvas`) when it hosts
                // multiple page subviews so paper elevation, spine gutter, blank verso, and text render
                // in a single crisp pass without double-compositing glyphs.
                if let docView = scroll.documentView, docView !== textView {
                    let docVisible = docView.visibleRect.intersection(docView.bounds)
                    let docInRoot = docView.convert(docVisible, to: rootView).intersection(viewport)
                    if docInRoot.width > 0, docInRoot.height > 0 {
                        let docLocal = docView.convert(docInRoot, from: rootView)
                        if let spreadRep = NSBitmapImageRep(
                            bitmapDataPlanes: nil,
                            pixelsWide: max(1, Int(ceil(docLocal.width * scale))),
                            pixelsHigh: max(1, Int(ceil(docLocal.height * scale))),
                            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
                        ) {
                            spreadRep.size = docLocal.size
                            if let bytes = spreadRep.bitmapData { memset(bytes, 0, spreadRep.bytesPerRow * spreadRep.pixelsHigh) }
                            docView.cacheDisplay(in: docLocal, to: spreadRep)
                            if let spreadPixels = spreadRep.cgImage {
                                let dest = outputRect(docInRoot)
                                outCtx.saveGState()
                                outCtx.clip(to: outputRect(viewport))
                                outCtx.interpolationQuality = .high
                                outCtx.draw(spreadPixels, in: dest)
                                outCtx.restoreGState()
                                compositedSpreadScrollViews.insert(ObjectIdentifier(scroll))
                            }
                        }
                    }
                }
            }
            if let scroll, compositedSpreadScrollViews.contains(ObjectIdentifier(scroll)) {
                continue
            }
            let visibleInRoot = textView.convert(local, to: rootView).intersection(viewport)
            guard visibleInRoot.width > 0, visibleInRoot.height > 0 else { continue }
            local = textView.convert(visibleInRoot, from: rootView)
            guard let native = NSBitmapImageRep(bitmapDataPlanes: nil,
                pixelsWide: max(1, Int(ceil(local.width * scale))),
                pixelsHigh: max(1, Int(ceil(local.height * scale))), bitsPerSample: 8,
                samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { continue }
            native.size = local.size
            if let bytes = native.bitmapData { memset(bytes, 0, native.bytesPerRow * native.pixelsHigh) }
            textView.cacheDisplay(in: local, to: native)
            guard let pixels = native.cgImage else { continue }
            let destination = outputRect(visibleInRoot)
            outCtx.saveGState()
            outCtx.clip(to: outputRect(viewport))
            outCtx.interpolationQuality = .high
            outCtx.draw(pixels, in: destination)
            let brightness = store.readerBrightness.isFinite ? min(1, max(0.25, store.readerBrightness)) : 1
            if brightness < 1 {
                outCtx.setFillColor(CGColor(gray: 0, alpha: 1 - brightness))
                outCtx.fill(destination)
            }
            outCtx.restoreGState()
        }

        // Replay actual production annotation and HUD leaves in tree order.
        // Retain ink, recall/fill/border styles and visibility; clip to PDF viewports.
        func walkProductionOverlays(_ v: NSView) {
            if v is PDFView { return }
            guard !v.isHidden && v.alphaValue > 0.01 else { return }
            let typeName = String(describing: type(of: v))
            let isAnnotationCanvas = v is ReaderInteractiveOverlayNSView
            let isHighlightBlendCanvas = v is ReaderHighlightBlendNSView
            if isAnnotationCanvas || isHighlightBlendCanvas || typeName.contains("MN4HeadlessHUDMirrorNSView")
                || typeName.contains("ReaderNativeProgressMirrorNSView") {
                let fullRect = v.convert(v.bounds, to: rootView)
                guard fullRect.width >= 16, fullRect.height >= 14 else { return }
                let readerViewports = pdfViews.map { $0.convert($0.bounds, to: rootView).intersection(rootView.bounds) }
                    + epubViewportRects
                let overlappingPVs = readerViewports.filter { $0.intersects(fullRect) }
                guard !overlappingPVs.isEmpty else { return }
                let subW = max(1, Int(round(fullRect.width * scale)))
                let subH = max(1, Int(round(fullRect.height * scale)))
                if let subRep = NSBitmapImageRep(
                    bitmapDataPlanes: nil,
                    pixelsWide: subW,
                    pixelsHigh: subH,
                    bitsPerSample: 8,
                    samplesPerPixel: 4,
                    hasAlpha: true,
                    isPlanar: false,
                    colorSpaceName: .deviceRGB,
                    bytesPerRow: 0,
                    bitsPerPixel: 0
                ) {
                    if let data = subRep.bitmapData {
                        memset(data, 0, subRep.bytesPerRow * subRep.pixelsHigh)
                    }
                    subRep.size = fullRect.size
                    NSGraphicsContext.saveGraphicsState()
                    if let subCtx = NSGraphicsContext(bitmapImageRep: subRep) {
                        NSGraphicsContext.current = subCtx
                        if (isAnnotationCanvas || isHighlightBlendCanvas) && v.isFlipped {
                            subCtx.cgContext.translateBy(x: 0, y: fullRect.height)
                            subCtx.cgContext.scaleBy(x: 1, y: -1)
                        }
                        v.draw(v.bounds)
                    }
                    NSGraphicsContext.restoreGraphicsState()
                    if let cg = subRep.cgImage {
                        let drawRect = CGRect(
                            x: fullRect.origin.x,
                            y: rootView.isFlipped ? (canvasSize.height - fullRect.maxY) : fullRect.origin.y,
                            width: fullRect.width,
                            height: fullRect.height
                        )
                        outCtx.saveGState()
                        let clipRects = overlappingPVs.map { pvR in
                            CGRect(
                                x: pvR.origin.x,
                                y: rootView.isFlipped ? (canvasSize.height - pvR.maxY) : pvR.origin.y,
                                width: pvR.width,
                                height: pvR.height
                            )
                        }
                        outCtx.clip(to: clipRects)
                        if isHighlightBlendCanvas {
                            outCtx.setBlendMode(store.palette.isDark ? .screen : .multiply)
                        }
                        outCtx.interpolationQuality = .high
                        outCtx.draw(cg, in: drawRect)
                        outCtx.restoreGState()
                    }
                }
                return
            }
            for sub in v.subviews { walkProductionOverlays(sub) }
        }
        let hostWin = rootView.window
        let savedOpaque = hostWin?.isOpaque ?? true
        let savedBg = hostWin?.backgroundColor
        hostWin?.isOpaque = false
        hostWin?.backgroundColor = .clear
        walkProductionOverlays(rootView)
        hostWin?.isOpaque = savedOpaque
        if let savedBg {
            hostWin?.backgroundColor = savedBg
        }
    }

    /// Captures AppKit-provided cells from the hidden window, including the system's
    /// inactive appearance. No painted circles or made-up control geometry.
    private static func compositeNativeWindowControls(
        window: NSWindow, into rep: NSBitmapImageRep, canvasSize: CGSize, scale: CGFloat
    ) -> [UIElementBoundingBox] {
        let controls: [(NSWindow.ButtonType, CGFloat, String)] = [
            (.closeButton, 20, "close"), (.miniaturizeButton, 40, "minimize"), (.zoomButton, 60, "zoom")
        ]
        var boxes: [UIElementBoundingBox] = []
        var union = CGRect.null
        for (kind, _, name) in controls {
            guard let button = window.standardWindowButton(kind) else { continue }
            let s = button.bounds.size
            guard s.width > 0, s.height > 0,
                  let nativeRep = NSBitmapImageRep(
                    bitmapDataPlanes: nil, pixelsWide: Int(ceil(s.width * scale)),
                    pixelsHigh: Int(ceil(s.height * scale)), bitsPerSample: 8,
                    samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
                  ) else { continue }
            nativeRep.size = s
            if let bytes = nativeRep.bitmapData {
                memset(bytes, 0, nativeRep.bytesPerRow * nativeRep.pixelsHigh)
            }
            NSGraphicsContext.saveGraphicsState()
            if let nativeContext = NSGraphicsContext(bitmapImageRep: nativeRep) {
                NSGraphicsContext.current = nativeContext
                button.cell?.draw(withFrame: button.bounds, in: button)
            }
            NSGraphicsContext.restoreGraphicsState()
            guard let root = window.contentView else { continue }
            // Measure the same controls already laid out by the app configurator.
            // The capture must never fix a product-layout error before reporting it.
            let actualInRoot = button.convert(button.bounds, to: root)
            let rect = CGRect(x: actualInRoot.minX,
                y: root.isFlipped ? actualInRoot.minY : root.bounds.height - actualInRoot.maxY,
                width: actualInRoot.width, height: actualInRoot.height)
            if let nativeImage = nativeRep.cgImage, let context = NSGraphicsContext(bitmapImageRep: rep)?.cgContext {
                context.saveGState()
                context.draw(nativeImage, in: CGRect(x: rect.minX, y: canvasSize.height - rect.maxY, width: rect.width, height: rect.height))
                context.restoreGState()
            }
            union = union.union(rect)
            boxes.append(UIElementBoundingBox(role: "nativeWindowButton", identifier: "macos." + name,
                label: name, x: Double(rect.minX), y: Double(rect.minY), width: Double(rect.width), height: Double(rect.height)))
        }
        if !union.isNull {
            boxes.insert(UIElementBoundingBox(role: "trafficLights", identifier: "macos.trafficLights",
                label: "Native AppKit window controls", x: Double(union.minX), y: Double(union.minY),
                width: Double(union.width), height: Double(union.height)), at: 0)
        }
        return boxes
    }

    /// PDFKit's vector pass covers siblings painted during the initial cache.
    /// Composite the mounted note papers and floating editor back in view order.
    private static func compositeNativeReaderOverlays(
        in rootView: NSView, into destination: NSBitmapImageRep,
        canvasSize: CGSize, scale: CGFloat
    ) {
        guard let context = NSGraphicsContext(bitmapImageRep: destination)?.cgContext else { return }
        func visit(_ view: NSView) {
            guard !view.isHidden, view.alphaValue > 0.01 else { return }
            let id = view.identifier?.rawValue
            let paper = id == "reader.extendedNoteOverlay"
            if id == "study.floatingCardEditor.scrim" || id == "study.floatingCardEditor" || paper {
                if paper && !view.subviews.contains(where: { !$0.isHidden && $0.frame.intersects(view.visibleRect) }) { return }
                let bounds = paper ? view.visibleRect.intersection(view.bounds) : view.bounds
                guard bounds.width > 8, bounds.height > 8,
                    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil,
                        pixelsWide: Int(ceil(bounds.width * scale)),
                        pixelsHigh: Int(ceil(bounds.height * scale)),
                        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                        isPlanar: false, colorSpaceName: .deviceRGB,
                        bytesPerRow: 0, bitsPerPixel: 0) else { return }
                bitmap.size = bounds.size
                if let bytes = bitmap.bitmapData {
                    memset(bytes, 0, bitmap.bytesPerRow * bitmap.pixelsHigh)
                }
                view.layoutSubtreeIfNeeded()
                view.cacheDisplay(in: bounds, to: bitmap)
                guard let image = bitmap.cgImage else { return }
                let rect = view.convert(bounds, to: rootView)
                let drawRect = CGRect(x: rect.minX,
                    y: rootView.isFlipped ? canvasSize.height - rect.maxY : rect.minY,
                    width: rect.width, height: rect.height)
                context.saveGState()
                context.clip(to: CGRect(origin: .zero, size: canvasSize))
                context.draw(image, in: drawRect)
                context.restoreGState()
                return
            }
            for child in view.subviews { visit(child) }
        }
        visit(rootView)
    }

    private static func sampleHex(in rep: NSBitmapImageRep, xPt: CGFloat, yFromTopPt: CGFloat, size: CGSize) -> String {
        let scaleX = CGFloat(rep.pixelsWide) / max(1.0, size.width)
        let scaleY = CGFloat(rep.pixelsHigh) / max(1.0, size.height)
        let px = max(0, min(rep.pixelsWide - 1, Int(round(xPt * scaleX))))
        let py = max(0, min(rep.pixelsHigh - 1, Int(round(yFromTopPt * scaleY))))
        guard let c = rep.colorAt(x: px, y: py)?.usingColorSpace(.sRGB) else { return "#000000" }
        return String(
            format: "#%02X%02X%02X",
            Int(round(c.redComponent * 255)),
            Int(round(c.greenComponent * 255)),
            Int(round(c.blueComponent * 255))
        )
    }

    private static func computeNonUniformRatio(in rep: NSBitmapImageRep) -> Double {
        let stepX = max(1, rep.pixelsWide / 40)
        let stepY = max(1, rep.pixelsHigh / 30)
        guard let base = rep.colorAt(x: 2, y: 2)?.usingColorSpace(.sRGB) else { return 0 }
        var total = 0
        var diff = 0
        for y in stride(from: 0, to: rep.pixelsHigh, by: stepY) {
            for x in stride(from: 0, to: rep.pixelsWide, by: stepX) {
                total += 1
                if let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) {
                    let delta = abs(c.redComponent - base.redComponent)
                        + abs(c.greenComponent - base.greenComponent)
                        + abs(c.blueComponent - base.blueComponent)
                    if delta > 0.02 {
                        diff += 1
                    }
                }
            }
        }
        guard total > 0 else { return 0 }
        return ((Double(diff) / Double(total)) * 1000).rounded() / 1000
    }

    private static func extractBoundingBoxes(from rootView: NSView, rootHeight: CGFloat) -> [UIElementBoundingBox] {
        var results: [UIElementBoundingBox] = []

        func walkView(_ view: NSView, depth: Int) {
            guard !view.isHidden && view.alphaValue > 0.01 && depth <= 30 else { return }
            let rectInRoot = view.convert(view.bounds, to: rootView)
            let topY = rootView.isFlipped ? rectInRoot.minY : (rootHeight - rectInRoot.maxY)
            let className = String(describing: type(of: view))
            let axID = view.accessibilityIdentifier()
            let viewID = !axID.isEmpty ? axID : (view.identifier?.rawValue ?? "")

            let isInterestingView = !viewID.isEmpty
                || className.contains("Split")
                || className.contains("PDF")
                || className.contains("MindMap")
                || className.contains("TextField")
                || className.contains("Search")
                || className.contains("Button")
                || className.contains("ScrollView")
                || className.contains("TableView")
                || className.contains("HUDMirror")

            if isInterestingView && rectInRoot.width >= 8 && rectInRoot.height >= 8 {
                let label = (view as? NSControl)?.stringValue
                    ?? view.accessibilityLabel()
                    ?? view.toolTip
                    ?? ""
                results.append(
                    UIElementBoundingBox(
                        role: className,
                        identifier: viewID,
                        label: String(label.prefix(80)),
                        x: rectInRoot.minX,
                        y: topY,
                        width: rectInRoot.width,
                        height: rectInRoot.height
                    )
                )
            }
            for sub in view.subviews {
                walkView(sub, depth: depth + 1)
            }
        }

        walkView(rootView, depth: 0)
        return results
    }

    private static func inferKeyRegions(
        elements: [UIElementBoundingBox],
        scene: HeadlessSnapshotScene,
        size: CGSize
    ) -> [String: UIElementBoundingBox] {
        var map: [String: UIElementBoundingBox] = [:]
        if let surface = elements.first(where: { $0.identifier == "snapshot.surface." + scene.rawValue }) {
            map["snapshotSurface"] = surface
        }
        for key in ["excerptSelectionAnchor", "excerptActionBar"] {
            if let box = elements.first(where: { $0.identifier == "snapshot." + key }) { map[key] = box }
        }
        if let tl = elements.first(where: { $0.role == "trafficLights" }) {
            map["trafficLights"] = tl
        }
        if scene.isLibraryScene && scene != .libraryReviewSession {
            map["expectedSidebar"] = UIElementBoundingBox(
                role: "region",
                identifier: "library.sidebar",
                label: "Left Navigation Sidebar",
                x: 0,
                y: 0,
                width: Double(MarginTokens.librarySidebarWidth),
                height: Double(size.height)
            )
            map["expectedLibraryTopBar"] = UIElementBoundingBox(
                role: "region",
                identifier: "library.topBar",
                label: "Right Shelf Header Bar",
                x: Double(MarginTokens.librarySidebarWidth + MarginTokens.Stroke.hairline),
                y: 0,
                width: Double(size.width - MarginTokens.librarySidebarWidth - MarginTokens.Stroke.hairline),
                height: Double(MarginTokens.libraryTopBarHeight)
            )
            map["expectedStage"] = UIElementBoundingBox(
                role: "region",
                identifier: "library.stage",
                label: "Right Content Shelf Stage",
                x: Double(MarginTokens.librarySidebarWidth + MarginTokens.Stroke.hairline),
                y: 0,
                width: Double(size.width - MarginTokens.librarySidebarWidth - MarginTokens.Stroke.hairline),
                height: Double(size.height)
            )
        } else {
            // Independent review chrome is a single 32pt production toolbar,
            // defined by ReviewDeckWorkspaceView, not the study title rail + subbar.
            let expectedChromeHeight: CGFloat = scene.isReviewDeckScene ? 32 : MarginTokens.topToolbarHeight
            map["expectedTopToolbar"] = UIElementBoundingBox(
                role: "region",
                identifier: scene.isReviewDeckScene ? "review.workspaceTitleRail"
                    : scene.isDocumentReaderScene ? "document.topToolbar" : "study.topToolbar",
                label: scene.isReviewDeckScene ? "Independent review toolbar"
                    : scene.isDocumentReaderScene ? "Document toolbar sharing the native title row"
                    : "Study toolbar sharing the native title row",
                x: 0,
                y: 0,
                width: Double(size.width),
                height: Double(expectedChromeHeight)
            )
            if scene == .omniSearch {
                let inset = Double(MarginTokens.Spacing.xl)
                let modalW = min(580.0, max(0.0, Double(size.width) - inset * 2))
                let topIn = min(max(inset, Double(size.height) * 0.10), max(0.0, Double(size.height) - inset))
                let modalH = min(520.0, max(0.0, Double(size.height) - topIn - inset))
                map["expectedOmniSearchModal"] = UIElementBoundingBox(
                    role: "region",
                    identifier: "omni.search.modal",
                    label: "ImmersiveSearch Modal",
                    x: (Double(size.width) - modalW) * 0.5,
                    y: topIn,
                    width: modalW,
                    height: modalH
                )
            }
        }
        if let editor = elements.first(where: { $0.identifier == "study.floatingCardEditor" }) {
            map["floatingCardEditor"] = editor
        }
        if let rail = elements.first(where: { $0.identifier == "review.workspaceTitleRail" }) {
            map["reviewTitleRail"] = rail
        }
        if let progress = elements.first(where: { $0.identifier == "reader.progressRail" }) {
            map["readerProgressRail"] = progress
        }
        if let toolbar = elements.first(where: { $0.identifier == "document.topToolbar" }) {
            map["documentToolbar"] = toolbar
        }
        if let toolbar = elements.first(where: { ["library.topToolbar", "document.topToolbar", "study.topToolbar", "review.workspaceTitleRail"].contains($0.identifier) }) {
            map["primaryToolbar"] = toolbar
        }
        if let workspace = elements.first(where: { $0.identifier == "document.workspace" }) {
            map["documentWorkspace"] = workspace
        }
        let documentDrawerIDs: [HeadlessSnapshotScene: String] = [
            .documentReaderDrawer: "reader.drawer.toc",
            .documentReaderThumbnails: "reader.drawer.thumbnails",
            .documentReaderBookmarks: "reader.drawer.bookmarks",
            .documentReaderAnnotations: "reader.drawer.annotations",
            .documentReaderExcerpts: "reader.drawer.excerpts"
        ]
        if let identifier = documentDrawerIDs[scene],
           let drawer = elements.first(where: { $0.identifier == identifier }) {
            map["readerDrawer"] = drawer
        }
        if let legacyRail = elements.first(where: {
            $0.identifier == "study.reviewTitleRail" || $0.identifier == "library.reviewTitleRail"
        }) {
            map["legacyReviewTitleRail"] = legacyRail
        }
        if let actualRoot = elements.first(where: { $0.identifier == "snapshot.root" }) {
            map["captureRoot"] = actualRoot
        }
        if let split = elements.first(where: { $0.role.contains("WorkspaceInteractiveSplitNSView") || $0.role.contains("NSSplitView") }) {
            map["splitContainer"] = split
        }
        if let docPane = elements.first(where: { $0.identifier == "study.documentPane" }) {
            map["documentPane"] = docPane
        }
        if let synthPane = elements.first(where: { $0.identifier == "study.synthesisPane" }) {
            map["synthesisPane"] = synthPane
        }
        if let mm = elements.first(where: {
            $0.identifier == "xmind.map.canvas" || $0.role.contains("MindMapInfiniteCanvasNSView")
        }) {
            map["mindMapCanvas"] = mm
        }
        if let pdf = elements.first(where: { $0.role.contains("PDFView") }) {
            map["pdfReader"] = pdf
        }
        if scene == .studyPenBox,
           let penHUD = elements.first(where: { $0.role.contains("MN4HeadlessHUDMirrorNSView") && $0.width >= 160 && $0.height <= 72 }) {
            map["penBoxCapsule"] = penHUD
        }
        if scene.isReviewDeckScene,
           let cardBox = elements.first(where: { $0.identifier == "review.flashcardCard" }) {
            map["flashcardCard"] = cardBox
        }
        return map
    }

    private static func measurePaneAlignment(
        scene: HeadlessSnapshotScene,
        keyRegions: [String: UIElementBoundingBox]
    ) -> (arrangement: String, topDelta: Double?, leftDelta: Double?, widthDelta: Double?)? {
        guard let doc = keyRegions["documentPane"], let synth = keyRegions["synthesisPane"],
              doc.width > 0, doc.height > 0, synth.width > 0, synth.height > 0 else { return nil }
        func delta(_ a: Double, _ b: Double) -> Double { (abs(a - b) * 100).rounded() / 100 }
        if scene.expectedPaneArrangement == "stacked" {
            return ("stacked", nil, delta(doc.x, synth.x), delta(doc.width, synth.width))
        }
        return ("side-by-side", delta(doc.y, synth.y), nil, nil)
    }

    private static func validateSnapshotIssues(
        scene: HeadlessSnapshotScene,
        size: CGSize,
        expectedPixelWidth: Int,
        expectedPixelHeight: Int,
        actualPixelWidth: Int,
        actualPixelHeight: Int,
        nonUniformRatio: Double,
        requiresPDFReader: Bool,
        requiresSecondPDF: Bool,
        keyRegions: [String: UIElementBoundingBox],
        elements: [UIElementBoundingBox],
        activeRoute: ActiveWorkspaceRoute,
        isMindMapVisible: Bool
    ) -> [String] {
        var issues: [String] = []
        if scene.isDocumentReaderScene {
            if case .documentReader = activeRoute {} else {
                issues.append("document_reader_route_mismatch")
            }
            if keyRegions["mindMapCanvas"] != nil || keyRegions["synthesisPane"] != nil {
                issues.append("document_reader_contains_study_pane")
            }
        } else if scene.isReviewDeckScene {
            if case .reviewDeck = activeRoute {} else {
                issues.append("review_deck_route_mismatch")
            }
            if keyRegions["legacyReviewTitleRail"] != nil {
                issues.append("review_deck_contains_legacy_workspace_chrome")
            }
        } else if scene.isLibraryScene {
            if case .library = activeRoute {} else {
                issues.append("library_route_mismatch")
            }
        }
        if (scene.isDocumentReaderScene || scene.isReviewDeckScene || scene.isLibraryScene)
            && isMindMapVisible {
            issues.append("non_study_route_reports_mindmap_visible")
        }
        if scene.isProductionSurfaceScene && keyRegions["snapshotSurface"] == nil {
            issues.append("missing_actual_production_surface_bounds:" + scene.rawValue)
        }
        if scene == .studyExcerptBar || scene == .studyExcerptPalette || scene == .documentReaderExcerptBar {
            for key in ["excerptSelectionAnchor", "excerptActionBar"] where keyRegions[key] == nil {
                issues.append("missing_actual_excerpt_overlay_bounds:" + key)
            }
        }
        if actualPixelWidth != expectedPixelWidth || actualPixelHeight != expectedPixelHeight {
            issues.append("pixel_dimensions_mismatch:\(actualPixelWidth)x\(actualPixelHeight)!=expected(\(expectedPixelWidth)x\(expectedPixelHeight))")
        }
        if !nonUniformRatio.isFinite || nonUniformRatio < 0.005 {
            issues.append("blank_or_uniform_render:\(nonUniformRatio)")
        }
        if scene.includesWindowTrafficLights {
            let nativeButtons = elements.filter { $0.role == "nativeWindowButton" }
            if nativeButtons.count != 3 {
                issues.append("native_window_controls_missing")
            }
            for button in nativeButtons {
                if abs(button.y + button.height / 2 - 16) > 0.25 || !(8...24).contains(button.width) {
                    issues.append("native_window_control_geometry_invalid:" + button.identifier)
                }
            }
        }
        // Compare independent actual AppKit viewport measurements, not expected
        // rectangles derived from the same constants being tested.
        let requiresSplitPanes = scene.expectedPaneArrangement != nil
        let usesOutlinePane = scene == .outline || scene.rawValue.hasPrefix("outline-")
        var requiredKeys: [String] = []
        if requiresSplitPanes {
            requiredKeys = ["splitContainer", "documentPane", "synthesisPane"]
            if requiresPDFReader { requiredKeys.append("pdfReader") }
            if !usesOutlinePane { requiredKeys.append("mindMapCanvas") }
        } else if scene == .mindmapDetail {
            requiredKeys = ["splitContainer", "synthesisPane", "mindMapCanvas"]
        } else if scene == .studyComparison {
            requiredKeys = ["splitContainer", "documentPane"]
            if requiresPDFReader { requiredKeys.append("pdfReader") }
        } else if scene.isDocumentReaderScene {
            requiredKeys = scene.isImmersiveReaderScene ? ["documentWorkspace"] : ["documentToolbar", "documentWorkspace"]
            if requiresPDFReader { requiredKeys.append("pdfReader") }
            if !scene.isImmersiveReaderScene && scene != .documentReaderProgressHidden { requiredKeys.append("readerProgressRail") }
            if [.documentReaderDrawer, .documentReaderThumbnails,
                .documentReaderBookmarks, .documentReaderExcerpts, .documentReaderAnnotations].contains(scene) {
                requiredKeys.append("readerDrawer")
            }
        } else if [.reviewDeck, .reviewCard, .reviewBack, .reviewFront, .reviewSourceCard, .libraryReviewSession].contains(scene) {
            requiredKeys = ["flashcardCard"]
        }
        if requiresSecondPDF {
            let count = elements.filter { $0.role == "MarginInteractivePDFView" || $0.role == "PDFView" }.count
            if count < (requiresPDFReader ? 2 : 1) { issues.append("comparison_pdf_view_missing") }
        }
        for key in requiredKeys {
            guard let box = keyRegions[key], box.width > 0, box.height > 0 else {
                issues.append("actual_scene_region_missing:" + key)
                continue
            }
        }
        if (scene.isImmersiveReaderScene || scene == .documentReaderProgressHidden) && keyRegions["readerProgressRail"] != nil {
            issues.append("immersive_reader_progress_still_visible")
        }
        if scene.isDocumentReaderScene, !scene.isImmersiveReaderScene,
           let progress = keyRegions["readerProgressRail"], let reader = keyRegions["pdfReader"],
           progress.width < reader.width * 0.75 {
            issues.append("reader_progress_rail_is_not_full_width")
        }
        if let alignment = measurePaneAlignment(scene: scene, keyRegions: keyRegions),
           let topDelta = alignment.topDelta, topDelta != 0 {
            issues.append("split_pane_top_mismatch:\(topDelta)pt;required=0.00pt")
        }
        let horizontalStack = scene.expectedPaneArrangement == "stacked"
        if requiresSplitPanes && !usesOutlinePane && !horizontalStack,
           let pdf = keyRegions["pdfReader"], let map = keyRegions["mindMapCanvas"],
           map.identifier != "xmind.map.canvas", abs(pdf.x - map.x) > 1 {
            // The legacy canvas has no header. Xmind has its own toolbar;
            // its split alignment is measured at the pane edges above.
            let delta = pdf.y - map.y
            let expectedTabStripOffset = MarginTokens.docTabBarHeight
            if abs(delta) > 0.25 && abs(delta - expectedTabStripOffset) > 0.25 {
                issues.append("reader_canvas_top_mismatch:\(delta)pt")
            }
        }
        if let map = keyRegions["mindMapCanvas"], map.identifier == "xmind.map.canvas",
           let pane = keyRegions["synthesisPane"],
           map.x < pane.x - 0.5 || map.x + map.width > pane.x + pane.width + 0.5
            || map.y <= pane.y || map.y + map.height > pane.y + pane.height + 0.5 {
            issues.append("xmind_canvas_outside_synthesis_pane")
        }
        if horizontalStack, let alignment = measurePaneAlignment(scene: scene, keyRegions: keyRegions),
           alignment.leftDelta != 0 || alignment.widthDelta != 0 {
            issues.append("vertical_split_edge_mismatch:left=\(alignment.leftDelta ?? 0)pt;width=\(alignment.widthDelta ?? 0)pt;required=0.00pt")
        }
        if NSApplication.shared.activationPolicy() != .prohibited {
            issues.append("application_activation_policy_not_prohibited")
        }
        if NSApplication.shared.windows.contains(where: { $0.isVisible }) {
            issues.append("visible_window_detected")
        }
        for (_, box) in keyRegions {
            if !box.x.isFinite || !box.y.isFinite || !box.width.isFinite || !box.height.isFinite || box.width < 0 || box.height < 0 || box.y < -1 {
                issues.append("invalid_key_region_bounds:\(box.identifier)")
            }
        }
        if let root = keyRegions["captureRoot"],
           abs(root.width - Double(size.width)) > 0.25 || abs(root.height - Double(size.height)) > 0.25 {
            issues.append("capture_root_size_mismatch")
        }
        func exceedsCanvas(_ box: UIElementBoundingBox) -> Bool {
            box.x < -0.25 || box.y < -0.25
                || box.y + box.height > Double(size.height) + 0.25
                || box.x + box.width > Double(size.width) + 0.25
        }
        for key in ["documentPane", "synthesisPane", "mindMapCanvas", "pdfReader", "floatingCardEditor", "snapshotSurface", "documentToolbar", "documentWorkspace", "readerDrawer", "reviewTitleRail"] {
            if let box = keyRegions[key], exceedsCanvas(box) {
                issues.append("actual_viewport_exceeds_canvas:" + key)
            }
        }
        for box in elements where box.role == "MarginInteractivePDFView" || box.role == "PDFView" {
            if exceedsCanvas(box) {
                issues.append("actual_pdf_viewport_exceeds_canvas:" + box.identifier)
            }
        }
        if scene.isReviewDeckScene {
            if let rail = keyRegions["reviewTitleRail"] {
                if abs(rail.x) > 0.25 || abs(rail.y) > 0.25
                    || (abs(rail.height - 28) > 0.5 && abs(rail.height - 32) > 0.5 && abs(rail.height - 60) > 0.5 && abs(rail.height - 64) > 0.5)
                    || abs(rail.width - Double(size.width)) > 0.25 {
                    issues.append("independent_review_toolbar_geometry_mismatch")
                }
            } else {
                issues.append("missing_actual_independent_review_toolbar")
            }
        }
        if scene.isDocumentReaderScene, let toolbar = keyRegions["documentToolbar"] {
            let expectedHeight = Double(DocumentReaderTopToolbarView.totalTopHeaderHeight(isFullScreen: false))
            if abs(toolbar.x) > 0.25 || abs(toolbar.y) > 0.25
                || (abs(toolbar.height - expectedHeight) > 0.5 && abs(toolbar.height - Double(MarginTokens.topToolbarHeight)) > 0.5)
                || abs(toolbar.width - Double(size.width)) > 0.25 {
                issues.append("document_toolbar_geometry_mismatch")
            }
        }
        if let controls = keyRegions["trafficLights"], let toolbar = keyRegions["primaryToolbar"] {
            // In two-tier MN4 headers (32pt traffic-light rail + Row 1 below), traffic lights sit cleanly
            // inside the top 32pt titlebar rail rather than sharing centerline with the full header.
            let isTwoTierHeader = toolbar.height >= 54
            let targetCenterY = isTwoTierHeader ? 16.0 : (toolbar.y + toolbar.height * 0.5)
            let centerDelta = abs((controls.y + controls.height * 0.5) - targetCenterY)
            if centerDelta > 3.0 {
                issues.append("native_toolbar_centerline_mismatch:\(centerDelta)pt")
            }
        }
        if scene == .cardEditor && keyRegions["floatingCardEditor"] == nil {
            issues.append("missing_actual_floating_card_editor")
        }
        if elements.isEmpty {
            issues.append("empty_element_tree")
        }
        if scene == .libraryReviewReturned
            && (keyRegions["reviewTitleRail"] != nil || keyRegions["legacyReviewTitleRail"] != nil) {
            issues.append("library_chrome_not_restored_after_review_return")
        }
        return issues
    }
}
