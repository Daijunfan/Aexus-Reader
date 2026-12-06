import Foundation
import AppKit
import CoreGraphics
import PDFKit
import MarginCore
import MindMapEngine
import ReviewEngine

@MainActor
public enum ShowcaseWorkspaceSeeder {
    private static let samplePDF1Name = "01_样本文档_为什么看懂了不等于学会.pdf"
    private static let samplePDF2Name = "02_拆_把阅读变成卡片.pdf"

    public static func seedIfEmpty(into store: MarginWorkspaceStore) {
        if ProcessInfo.processInfo.environment["AEXUS_SKIP_SEED"] == "1" {
            return
        }
        guard store.documents.isEmpty && store.studySets.isEmpty else {
            return
        }
        guard store.database.listDocuments(includeTrashed: true).isEmpty &&
              store.database.listStudySets(includeTrashed: true).isEmpty else {
            return
        }

        let db = store.database
        let fm = FileManager.default
        let mediaDir = db.mediaDirectoryURL
        try? fm.createDirectory(at: mediaDir, withIntermediateDirectories: true)

        // 1. Create Category Folders: 「精读方法论」 & 「计算机与数学」
        let methodologyFolder = CategoryFolder(
            name: "精读方法论",
            iconName: "book.closed",
            sortOrder: 0
        )
        let csMathFolder = CategoryFolder(
            name: "计算机与数学",
            iconName: "function",
            sortOrder: 1
        )
        try? db.inTransaction {
            try db.upsertFolder(methodologyFolder)
            try db.upsertFolder(csMathFolder)
        }
        store.folders = db.listFolders()

        // 2. Synthesize Original Built-In Sample PDFs into db.mediaDirectoryURL
        let copiedDoc1URL = ensureSamplePDF(
            destinationURL: mediaDir.appendingPathComponent(samplePDF1Name),
            title: "为什么看懂了不等于学会",
            pages: [
                (
                    "为什么看懂了不等于学会 · 主动学习实证",
                    """
                    2019 年，哈佛大学物理系做了一项对比实验（Deslauriers et al., 2019）：将同一批本科生随机分为传统名师讲座组与主动探索组。讲座组课堂节奏行云流水，学生们普遍感觉「听得非常明白」，自我评估掌握度极高。

                    然而课后测验的结果完全相反——主动学习组的客观成绩显著高于传统讲座组，尽管他们在课堂上觉得更吃力、主观获得感更低。

                    这一发现揭示了精读的核心悖论：阅读体验越顺滑，大脑越容易停留在「识别字面意义」的浅层通道，而没有启动真正的编码与提取重构。真正有效的学习，需要把线性文本拆解成可独立检验的观点、证据与反例。

                    实践建议：每读完一节关键论述，先合上原文，用自己的话在脑图中写出一句 15 字以内的核心命题，再对照原文检验盲区。
                    """
                ),
                (
                    "流畅性错觉与艾宾浩斯遗忘曲线",
                    """
                    教授讲得越清楚、文章写得越流畅，读者的「流畅性错觉」就越强——你以为自己掌握了整段推理，实则只是在跟随作者铺好的台阶滑行。

                    早在 1885 年，心理学家艾宾浩斯通过无意义音节记忆实验定量测出：在缺乏主动提取干预的条件下，学完 20 分钟后便会遗忘约 42%，一小时后遗忘超过 56%，一天之后将近 70% 的新信息都会流失。

                    单纯反复通读（Re-reading）和机械高亮（Passive Highlighting）虽然带来视觉上的「熟悉感」，却几乎不能提升长期记忆稳定性。只有把关键句转化为结构化卡片，并通过间隔提取重新激活神经连接，遗忘斜率才会显著放缓。
                    """
                ),
                (
                    "合意困难与主动回忆引擎",
                    """
                    认知心理学家 Robert Bjork 将这种「短期费力、长期高效」的学习机制称为「有益的困难」（Desirable Difficulties）。那些让你稍作停顿、试图回忆却一时卡壳的时刻，恰恰是长期记忆巩固最剧烈的窗口。

                    延迟一周后的测试数据反复验证：阅读 1 遍并配合 3 次主动回想（Active Recall），其保持率显著高于连续重读 4 遍，优势幅度常常超过 50%。

                    在 Aexus Reader 中，你可以在阅读 PDF / EPUB 时直接摘录重点、创建挖空卡片（Cloze）、在页边扩展画布中推导批注，并将卡片自动挂载进 XMind 风格脑图与 FSRS v5 间隔复习队列，形成完整的认知闭环。
                    """
                ),
                (
                    "延伸阅读与参考文献",
                    """
                    1. Bjork, R. A., & Bjork, E. L. (2011). Making things hard on yourself, but in a good way: Creating desirable difficulties to enhance learning. Psychology and the Real World.

                    2. Deslauriers, L., McCarty, L. S., Miller, K., Callaghan, K., & Kestin, G. (2019). Measuring actual learning versus feeling of learning in response to being actively engaged in the classroom. PNAS, 116(39), 19251–19257.

                    3. Karpicke, J. D., & Roediger, H. L. (2008). The critical importance of retrieval for learning. Science, 319(5865), 966–968.

                    4. Ye, J. et al. (2022–2024). A Stochastic Shortest Path Algorithm for Optimizing Spaced Repetition Scheduling (FSRS v5).
                    """
                )
            ]
        )
        let copiedDoc2URL = ensureSamplePDF(
            destinationURL: mediaDir.appendingPathComponent(samplePDF2Name),
            title: "拆：把阅读变成卡片",
            pages: [
                (
                    "拆：把线性阅读变成原子卡片",
                    """
                    精读不是机械划线，而是把整页文字中值得反复调用的判断单独切出来。拆，是把线性阅读变成卡片：每一张卡片都可以被独立命名、赋予标签、拖拽进知识结构、加入复习卡组，并一键回到原文出处。

                    卡片有两条最核心的入口：正文摘录（精准锁定 PDF/EPUB 原文坐标）与页边留白（贴着原文长出你自己的追问、反例与公式推导）。两者在脑图中共享统一的节点拓扑，随时可合并、拆分或建立跨文档关联。
                    """
                ),
                (
                    "换说法与长出来",
                    """
                    摘录之后的第一步不是堆叠原文，而是用自己的话重写卡片标题。这个「翻译」动作迫使大脑把信息从作者的表达转化为你的内在模型。

                    当某段论述让你觉得「好像懂了但说不清」，就在页边扩展画布中写下你的具体例子或反例。卡片不再是静态剪贴板，而是持续生长的思考单元。
                    """
                ),
                (
                    "四步知识重构闭环",
                    """
                    切出来 → 换说法 → 长出来 → 放进去。每一张卡片都可以在脑图里自由拖拽重组、添加总结框与关系连线、切换为大纲或实时 Markdown/Mermaid 代码视图，并在 FSRS v5 复习引擎中按最优遗忘临界点自动唤起。
                    """
                )
            ]
        )

        let extraSpecs: [(String, String, [(String, String)])] = [
            (
                "03_结构_把卡片放进一棵能继续长的树.pdf",
                "03_结构_把卡片放进一棵能继续长的树",
                [
                    ("结构：从碎片卡片到可视化知识树", "把散落的摘录按逻辑层级组织进脑图：支持自由拖拽重组、彩虹分支、摘要框、关系连线与大纲/Markdown/Mermaid 实时双向代码编辑。"),
                    ("双栏联动与即时回源", "在左文档、右脑图（或四向分屏）中，点击脑图节点即可精准高亮回跳原文段落；修改文档摘录也会即时同步到脑图与复习卡组。")
                ]
            ),
            (
                "05_忘_让少数关键点在时间里回来找你.pdf",
                "05_忘_让少数关键点在时间里回来找你",
                [
                    ("忘：用 FSRS v5 科学对抗遗忘", "将高价值卡片与挖空题加入复习卡组。内置 FSRS v5 与 SM-2 双调度引擎，完全离线记录稳定性、难度与可提取性，按最优间隔提醒复习。"),
                    ("可携带的本地知识资产", "所有阅读批注、手写图层、扩展笔记、脑图与复习记录均保存在本地 SQLite 与标准开放格式中，支持一键导出 .xmind、Markdown、Anki .apkg 与完整备份包。")
                ]
            )
        ]
        var extraURLs: [URL] = []
        for (fileName, title, pages) in extraSpecs {
            let dst = ensureSamplePDF(
                destinationURL: mediaDir.appendingPathComponent(fileName),
                title: title,
                pages: pages
            )
            if fm.fileExists(atPath: dst.path) {
                extraURLs.append(dst)
            }
        }

        let importedDocs = store.importDocuments(
            urls: [copiedDoc1URL, copiedDoc2URL] + extraURLs,
            intoFolderID: nil
        )
        guard importedDocs.count >= 2 else { return }

        let cleanTitles: [String: String] = [
            "01_样本文档_为什么看懂了不等于学会": "为什么看懂了不等于学会",
            "02_拆_把阅读变成卡片": "拆：把阅读变成卡片",
            "03_结构_把卡片放进一棵能继续长的树": "结构：把卡片放进知识树",
            "04_想_想起来连起来对回来": "想：想起来·连起来·对回来",
            "05_忘_让少数关键点在时间里回来找你": "忘：让关键点在时间里回来",
            "06_揭示_你刚才到底做了什么": "揭示：主动精读全闭环"
        ]

        var updatedDocs: [MarginDocument] = importedDocs
        for idx in updatedDocs.indices {
            if let clean = cleanTitles[updatedDocs[idx].title] {
                updatedDocs[idx].title = clean
            }
            if idx >= 4 {
                updatedDocs[idx].folderID = methodologyFolder.id
            }
        }

        updatedDocs[0].tags = ["认知科学", "主动回忆"]
        updatedDocs[0].bookmarks = [0, 2]

        updatedDocs[1].tags = ["卡片精读", "知识拆解"]
        updatedDocs[1].bookmarks = [0, 1]

        let csPaperURL = ensureSamplePDF(
            destinationURL: mediaDir.appendingPathComponent("Transformer_与_FSRS_记忆动力学导论.pdf"),
            title: "Transformer 与 FSRS 记忆动力学导论",
            pages: [
                (
                    "Scaled Dot-Product Attention 与表征检索",
                    """
                    Attention(Q, K, V) = softmax(QK^T / sqrt(d_k)) V。

                    从认知记忆视角审视，神经记忆提取可视为以当前线索向量 Q 对长期记忆键值库 (K, V) 的稀疏软寻址。分母中的缩放因子 sqrt(d_k) 防止高维内积方差过大导致 softmax 进入梯度饱和区，确保注意力权重在关键语义维度上保持高区分度。

                    同样地，结构化脑图与原子卡片标题本质上是在为长期记忆构建高信噪比的检索键（Key），让大脑在需要时能以极低延迟命中正确的值表征（Value）。
                    """
                ),
                (
                    "FSRS v5 幂律遗忘曲线与最优复习间隔",
                    """
                    R(t, S) = (1 + 19/81 * t / S)^(-0.5)。

                    其中 t 表示距上次复习经过的天数，S 表示记忆稳定性（即提取概率 R 恰好降至 90% 所需的时间间隔）。FSRS v5 通过 DSR 三状态模型（Difficulty 难度、Stability 稳定性、Retrievability 可提取性）对每张卡片独立建模。

                    当提取概率 R 逼近目标保留率（通常设为 90%）时执行主动回忆，记忆稳定性 S 获得最大边际增益，以最少复习次数换取最高长期留存率。
                    """
                )
            ]
        )
        let csImported = store.importDocuments(urls: [csPaperURL], intoFolderID: csMathFolder.id)
        var csDoc = csImported.first
        if var d = csDoc {
            d.title = "Transformer 与 FSRS 记忆动力学导论"
            d.tags = ["计算机与数学", "FSRS"]
            csDoc = d
        }

        let doc1 = updatedDocs[0]
        let doc2 = updatedDocs[1]

        try? db.inTransaction {
            for d in updatedDocs {
                try db.upsertDocument(d)
            }
            if let d = csDoc {
                try db.upsertDocument(d)
            }
        }

        let mountedDocIDs = Array(updatedDocs.prefix(3).map(\.id))

        // 3. Create Multi-Document StudySet on Root Shelf (Default: Left MindMap + Right Document)
        let now = Date()
        let studySet = StudySet(
            id: "A6000000-0000-4000-8000-000000000003",
            title: "认知科学与主动精读",
            documentIDs: mountedDocIDs,
            activeDocumentID: doc1.id,
            layoutStyle: .treeRight,
            splitOrientation: .leftMapRightDoc,
            splitRatio: 0.54,
            viewMode: .splitDocAndMindMap,
            autoAddToMindMap: true,
            autoInsertAsChild: true,
            autoOCR: false,
            folderID: nil,
            tags: ["主动回忆", "FSRS"],
            isPinned: true,
            createdAt: now.addingTimeInterval(-14 * 86400),
            updatedAt: now
        )

        // 4. Construct 18 Rich 16-Color MindMap Cards + Excerpts + Cloze + Markdown/LaTeX Comments
        var excerpts: [Excerpt] = []
        var nodes: [MindMapNode] = []

        func makeExcerpt(
            docID: String,
            page: Int,
            text: String,
            rect: CodableRect,
            color: Int,
            clozeTarget: String? = nil,
            clozeHint: String? = nil,
            tags: [String] = []
        ) -> Excerpt {
            var spans: [ClozeSpan] = []
            if let target = clozeTarget {
                let ns = text as NSString
                let range = ns.range(of: target)
                if range.location != NSNotFound {
                    spans.append(ClozeSpan(
                        clozeIndex: 1,
                        location: range.location,
                        length: range.length,
                        answerText: target,
                        hint: clozeHint
                    ))
                }
            }
            let ex = Excerpt(
                studySetID: studySet.id,
                documentID: docID,
                pageIndex: page,
                kind: .text,
                text: text,
                rects: [rect],
                colorIndex: color,
                clozeSpans: spans,
                tags: tags,
                isEmphasis: !spans.isEmpty,
                createdAt: now.addingTimeInterval(-13 * 86400)
            )
            excerpts.append(ex)
            return ex
        }

        func linkExcerpt(_ excerptID: String, toNodeID nodeID: String) {
            if let idx = excerpts.firstIndex(where: { $0.id == excerptID }) {
                excerpts[idx].linkedNodeID = nodeID
            }
        }

        // Root Node (Color 2: Authentic MN4 Sky Blue)
        let rootNode = MindMapNode(
            studySetID: studySet.id,
            parentID: nil,
            title: "认知科学与主动精读",
            bodyText: "",
            documentID: doc1.id,
            pageIndex: 0,
            tags: [],
            colorIndex: 2,
            width: 204,
            height: 44,
            sortOrder: 0
        )
        nodes.append(rootNode)

        // ==================== Branch A: 为什么看懂了不等于学会 (Doc 1) ====================
        let branchIllusion = MindMapNode(
            studySetID: studySet.id,
            parentID: rootNode.id,
            title: "一、认知陷阱与合意困难实证",
            bodyText: "主观「听懂了」往往源于知觉流畅性，而非真正的神经提取通路构建。",
            documentID: doc1.id,
            pageIndex: 0,
            tags: ["认知科学", "实证"],
            colorIndex: 3, // Sakura Pink
            width: 248,
            height: 94,
            sortOrder: 0
        )
        nodes.append(branchIllusion)

        // Card A1: Harvard 2019 Experiment (Color 0: Lemon Yellow)
        let exHarvard = makeExcerpt(
            docID: doc1.id,
            page: 0,
            text: "2019 年，哈佛大学物理系做了一个实验（Deslauriers et al., 2019）：主动学习组的客观考试成绩显著高于名师传统讲座组，但主观获得感却更低。",
            rect: CodableRect(x: 74, y: 601, width: 398, height: 18),
            color: 0,
            tags: ["哈佛实验", "元认知"]
        )
        let exHarvardScore = makeExcerpt(
            docID: doc1.id,
            page: 0,
            text: "课后考试，主动学习组的成绩显著更高。传统讲座组自信满满觉得全懂了，实则停留在被动跟随。",
            rect: CodableRect(x: 74, y: 503, width: 386, height: 18),
            color: 0,
            tags: ["卡片合并示范"]
        )
        let cardHarvard = MindMapNode(
            studySetID: studySet.id,
            parentID: branchIllusion.id,
            title: "哈佛物理系对照实验 (Deslauriers 2019)",
            bodyText: exHarvard.text + "\n\n" + exHarvardScore.text,
            excerptID: exHarvard.id,
            mergedExcerptIDs: [exHarvardScore.id],
            documentID: doc1.id,
            pageIndex: 0,
            highlightRect: exHarvard.rects.first,
            comments: [
                CommentBlock(
                    kind: .markdown,
                    content: "- **对照组（传统讲授）**：板书流畅 → 主观评分高，实测得分低\n- **实验组（主动试错）**：过程卡顿 → 主观焦虑，**实测掌握率显著胜出**"
                )
            ],
            tags: ["哈佛实验", "元认知偏差"],
            colorIndex: 0,
            width: 262,
            height: 146,
            sortOrder: 0
        )
        linkExcerpt(exHarvard.id, toNodeID: cardHarvard.id)
        linkExcerpt(exHarvardScore.id, toNodeID: cardHarvard.id)
        nodes.append(cardHarvard)

        // Card A2: Fluency Illusion (Color 1: Amber Orange)
        let exFluency = makeExcerpt(
            docID: doc1.id,
            page: 1,
            text: "教授讲得越清楚，学生的流畅性错觉越强——「我都听懂了」，但其实大脑只是在跟随，没有在加工。",
            rect: CodableRect(x: 284, y: 676, width: 236, height: 18),
            color: 1,
            clozeTarget: "流畅性错觉",
            clozeHint: "认知心理学概念",
            tags: ["流畅性错觉", "高频考点"]
        )
        var cardFluency = MindMapNode(
            studySetID: studySet.id,
            parentID: branchIllusion.id,
            title: "流畅性错觉陷阱 (Illusion of Competence)",
            bodyText: "教授讲得越清楚，学生的 {{c1::流畅性错觉}} 越强——翻看解析觉得简单，是因为工作记忆里残留着线索而非独立提取。",
            excerptID: exFluency.id,
            documentID: doc1.id,
            pageIndex: 1,
            highlightRect: exFluency.rects.first,
            comments: [
                CommentBlock(
                    kind: .markdown,
                    content: "> 检验铁律：**合上原文与答案**，仅凭题干或卡片标题能否完整复现推导链条？"
                )
            ],
            tags: ["流畅性错觉", "高频考点"],
            colorIndex: 1,
            width: 262,
            height: 132,
            sortOrder: 1
        )
        linkExcerpt(exFluency.id, toNodeID: cardFluency.id)

        // Card A3: Ebbinghaus Decay (Color 3: Rose Pink)
        let exEbbinghaus = makeExcerpt(
            docID: doc1.id,
            page: 1,
            text: "早在 1885 年，心理学家艾宾浩斯就发现：学完东西 20 分钟后忘了 42%；一小时后忘了 56%；一天之后，将近 70% 的信息都消失了。",
            rect: CodableRect(x: 74, y: 506, width: 320, height: 36),
            color: 3,
            clozeTarget: "70%",
            clozeHint: "24小时遗忘比例",
            tags: ["艾宾浩斯", "遗忘曲线"]
        )
        let cardEbbinghaus = MindMapNode(
            studySetID: studySet.id,
            parentID: branchIllusion.id,
            title: "艾宾浩斯指数级早期遗忘 (1885)",
            bodyText: "无检索干预条件下：20 分钟遗忘 42%，1 小时遗忘 {{c1::56%}}，24 小时后近 {{c2::70%}} 的新输入信息快速消退。",
            excerptID: exEbbinghaus.id,
            documentID: doc1.id,
            pageIndex: 1,
            highlightRect: exEbbinghaus.rects.first,
            tags: ["艾宾浩斯", "遗忘曲线"],
            colorIndex: 3,
            width: 256,
            height: 110,
            sortOrder: 2
        )
        linkExcerpt(exEbbinghaus.id, toNodeID: cardEbbinghaus.id)

        // Card A4: Bjork Desirable Difficulties & {{c1::主动回忆}} (Color 4: Sakura Blush)
        let exDesirable = makeExcerpt(
            docID: doc1.id,
            page: 2,
            text: "心理学家 Bjork 把这种现象叫做「有益的困难」（desirable difficulties）：那些「有点卡」「有点慢」的时刻，往往正是主动回忆发生的地方。",
            rect: CodableRect(x: 74, y: 597, width: 419, height: 84),
            color: 4,
            clozeTarget: "主动回忆",
            clozeHint: "Active Recall",
            tags: ["合意困难", "主动回忆"]
        )
        var cardActiveRecall = MindMapNode(
            studySetID: studySet.id,
            parentID: branchIllusion.id,
            title: "合意困难与核心引擎：主动回忆",
            bodyText: "Bjork 提出「有益的困难」：短期检索吃力但长期保持率高出 50%+，必须通过 {{c1::主动回忆}} 逆转被动阅读遗忘。",
            excerptID: exDesirable.id,
            documentID: doc1.id,
            pageIndex: 2,
            highlightRect: exDesirable.rects.first,
            comments: [
                CommentBlock(
                    kind: .markdown,
                    content: "**实验数据对比**：一周后延迟测试中，`看 1 遍 + 主动回想 3 遍` 显著碾压 `连续重读 4 遍`（提升 `>50%`）。"
                )
            ],
            tags: ["合意困难", "主动回忆"],
            colorIndex: 4,
            width: 262,
            height: 136,
            sortOrder: 3
        )
        linkExcerpt(exDesirable.id, toNodeID: cardActiveRecall.id)

        // Card A5: Primary Literature Reference (Color 14: Mist Gray)
        let exCitation = makeExcerpt(
            docID: doc1.id,
            page: 3,
            text: "Bjork, R. A., & Bjork, E. L. (2011). Making things hard on yourself, but in a good way: Creating desirable difficulties to enhance learning.",
            rect: CodableRect(x: 86, y: 725, width: 380, height: 18),
            color: 14,
            tags: ["文献溯源"]
        )
        let cardCitation = MindMapNode(
            studySetID: studySet.id,
            parentID: branchIllusion.id,
            title: "奠基文献溯源 (Bjork & Bjork 2011)",
            bodyText: exCitation.text,
            excerptID: exCitation.id,
            documentID: doc1.id,
            pageIndex: 3,
            highlightRect: exCitation.rects.first,
            tags: ["文献溯源"],
            colorIndex: 14,
            width: 252,
            height: 98,
            sortOrder: 4
        )
        linkExcerpt(exCitation.id, toNodeID: cardCitation.id)

        // ==================== Branch B: 拆：把阅读变成卡片 (Doc 2) ====================
        let branchDeconstruct = MindMapNode(
            studySetID: studySet.id,
            parentID: rootNode.id,
            title: "二、卡片化拆解与树状重构闭环",
            bodyText: "基于第二份 PDF《拆：把阅读变成卡片》，把线性段落转化为可拖拽、可合并、可回源的原子节点。",
            documentID: doc2.id,
            pageIndex: 0,
            tags: ["卡片精读", "方法论"],
            colorIndex: 1, // Mint Green
            width: 252,
            height: 96,
            sortOrder: 1
        )

        // Card B1: Atomic Card Unit (Color 11: Sprout Lime)
        let exAtomic = makeExcerpt(
            docID: doc2.id,
            page: 0,
            text: "拆，是把线性阅读变成卡片。最基本的知识单元是卡片：可以被命名、拖动、放进结构、加入复习、回到出处。",
            rect: CodableRect(x: 74, y: 672, width: 392, height: 18),
            color: 11,
            clozeTarget: "把线性阅读变成卡片",
            tags: ["原子卡片"]
        )
        let cardAtomic = MindMapNode(
            studySetID: studySet.id,
            parentID: branchDeconstruct.id,
            title: "原子知识单元：从线性文本到二维卡片",
            bodyText: "「拆」不是机械划线，而是 {{c1::把线性阅读变成卡片}}，赋予每条核心判断独立标题与空间拓扑位置。",
            excerptID: exAtomic.id,
            documentID: doc2.id,
            pageIndex: 0,
            highlightRect: exAtomic.rects.first,
            tags: ["原子卡片", "知识颗粒度"],
            colorIndex: 11,
            width: 258,
            height: 108,
            sortOrder: 0
        )
        linkExcerpt(exAtomic.id, toNodeID: cardAtomic.id)

        // Card B2: Dual Portals - Excerpt & Margin Blank (Color 9: Glacier Cyan)
        let exDualEntry = makeExcerpt(
            docID: doc2.id,
            page: 0,
            text: "摘录：从正文里切出来的一张卡；留白：贴着原文长出来的一张卡。摘录和留白是同一体系的两种入口。",
            rect: CodableRect(x: 98, y: 593, width: 280, height: 34),
            color: 9,
            tags: ["双入口", "留白思考"]
        )
        let cardDualEntry = MindMapNode(
            studySetID: studySet.id,
            parentID: branchDeconstruct.id,
            title: "双源入口：正文切出摘录 + 页边长出留白",
            bodyText: exDualEntry.text,
            excerptID: exDualEntry.id,
            documentID: doc2.id,
            pageIndex: 0,
            highlightRect: exDualEntry.rects.first,
            comments: [
                CommentBlock(
                    kind: .markdown,
                    content: "1. **摘录卡 (`⌘E`)**：锚定作者核心论断与精确坐标\n2. **留白/批注卡**：记录个人反例、推导疑问与跨书联结"
                )
            ],
            tags: ["双入口", "留白思考"],
            colorIndex: 9,
            width: 258,
            height: 128,
            sortOrder: 1
        )
        linkExcerpt(exDualEntry.id, toNodeID: cardDualEntry.id)

        // Card B3: Paraphrasing & Translation Pathway (Color 12: Olive Gold)
        let exParaphrase = makeExcerpt(
            docID: doc2.id,
            page: 1,
            text: "用自己的话重新概括，迫使你把信息从\"作者的表达\"翻译成\"你的理解\"。流畅性错觉：我以为我在学习，其实我只是在认字。",
            rect: CodableRect(x: 103, y: 415, width: 400, height: 36),
            color: 12,
            clozeTarget: "你的理解",
            tags: ["费曼重述", "编码通路"]
        )
        var cardParaphrase = MindMapNode(
            studySetID: studySet.id,
            parentID: branchDeconstruct.id,
            title: "重述与留白检验：从认字到语义重构",
            bodyText: "提炼卡片标题迫使大脑将「作者的表达」重编码为「{{c1::你的理解}}」，直接阻断被动认字错觉。",
            excerptID: exParaphrase.id,
            documentID: doc2.id,
            pageIndex: 1,
            highlightRect: exParaphrase.rects.first,
            tags: ["费曼重述", "编码通路"],
            colorIndex: 12,
            width: 258,
            height: 112,
            sortOrder: 2
        )
        linkExcerpt(exParaphrase.id, toNodeID: cardParaphrase.id)

        // Card B4: 4-Stage Closed Loop (Color 13: Walnut Brown)
        let exFourSteps = makeExcerpt(
            docID: doc2.id,
            page: 2,
            text: "你做了四步：切出来 → 换说法 → 长出来 → 放进去。把一页线性阅读变成了几张可以操作的卡片，并且让它们有了位置。",
            rect: CodableRect(x: 137, y: 535, width: 340, height: 22),
            color: 13,
            clozeTarget: "切出来 → 换说法 → 长出来 → 放进去",
            tags: ["四步闭环", "精读工作流"]
        )
        let cardFourSteps = MindMapNode(
            studySetID: studySet.id,
            parentID: branchDeconstruct.id,
            title: "四步知识编排工作流",
            bodyText: "核心流程：{{c1::切出来}}（划词/OCR）→ {{c2::换说法}}（提炼标题）→ {{c3::长出来}}（批注追问）→ {{c4::放进去}}（归入层级树）。",
            excerptID: exFourSteps.id,
            documentID: doc2.id,
            pageIndex: 2,
            highlightRect: exFourSteps.rects.first,
            tags: ["四步闭环", "精读工作流"],
            colorIndex: 13,
            width: 258,
            height: 114,
            sortOrder: 3
        )
        linkExcerpt(exFourSteps.id, toNodeID: cardFourSteps.id)

        // ==================== Branch C: 形式化建模与 120Hz 架构（含 LaTeX 公式 + 可下钻子脑图） ====================
        let branchMathCS = MindMapNode(
            studySetID: studySet.id,
            parentID: rootNode.id,
            hasChildMindMap: true, // Drillable Sub-MindMap!
            title: "三、认知变分推断与 FSRS 数学建模",
            bodyText: "将大脑心智模型更新映射为变分自由能优化，并结合 FSRS v5 幂律遗忘方程精确调度复习间隔（含可下钻子脑图）。",
            documentID: doc1.id,
            pageIndex: 2,
            comments: [
                CommentBlock(
                    kind: .latex,
                    content: #"\mathcal{L}(\theta) = \mathbb{E}_{q}[\log p(x,z)]"#
                ),
                CommentBlock(
                    kind: .markdown,
                    content: "包含 **独立子脑图 (`hasChildMindMap = true`)**：可点击节点右上角子脑图入口下钻查看完整 ELBO 推导与 120Hz R-Tree 渲染管线。"
                )
            ],
            tags: ["计算机与数学", "LaTeX公式", "子脑图"],
            colorIndex: 15, // Lilac Purple
            width: 268,
            height: 150,
            sortOrder: 2
        )

        // Card C1 (Main Canvas child of Branch C? Wait: if Branch C hasChildMindMap, let's check!)
        // Wait: in MarginWorkspaceStore.visibleMindMapNodes:
        // Main canvas shows nodes where `childMindMapOwnerID == nil`.
        // Sub-MindMap (`activeChildMindMapOwnerID == subMapHubNode.id`) shows `subMapHubNode` + nodes where `childMindMapOwnerID == subMapHubNode.id`!
        // Let's keep C1 & C2 visible RIGHT ON THE MAIN CANVAS (`childMindMapOwnerID == nil`), and make C2 (`cardSubMapPortal`) have `hasChildMindMap = true` with 3 rich child nodes inside its sub-mindmap (`childMindMapOwnerID = cardSubMapPortal.id`)!
        // That way on the Main Canvas the user immediately sees LaTeX formulas, FSRS equations, CrossLinks, AND the Sub-MindMap portal badge, and clicking into `cardSubMapPortal` opens a dedicated 4-node Sub-MindMap!

        // Let's adjust branchMathCS to be a normal main-canvas branch (`hasChildMindMap: false`), and make `cardSubMapPortal` the drillable `hasChildMindMap: true` hub!
        var mainBranchMathCS = branchMathCS
        mainBranchMathCS.hasChildMindMap = false

        // Card C1: FSRS v5 Mathematical Scheduler (Color 8: Sky Blue)
        var cardFSRSModel = MindMapNode(
            studySetID: studySet.id,
            parentID: mainBranchMathCS.id,
            title: "FSRS v5 双组件记忆动力学 (DSR)",
            bodyText: "以记忆稳定性 S (Stability) 与内在难度 D (Difficulty) 刻画提取概率 R(t,S)，目标保持率锚定 {{c1::90%}}。",
            documentID: doc1.id,
            pageIndex: 2,
            comments: [
                CommentBlock(
                    kind: .latex,
                    content: #"R(t, S) = \left(1 + \frac{19}{81} \cdot \frac{t}{S}\right)^{-0.5}"#
                ),
                CommentBlock(
                    kind: .markdown,
                    content: "当提取难度越接近临界遗忘点（`R ≈ 0.90`）且通过 **主动回忆** 成功检索时，稳定性增量 `S'/S` 达到理论峰值。"
                )
            ],
            tags: ["FSRS", "间隔重复", "LaTeX公式"],
            colorIndex: 8,
            width: 264,
            height: 152,
            sortOrder: 0
        )

        // Card C2: Variational Free Energy & ELBO (Color 5: Lilac Purple, hasChildMindMap = true!)
        let cardVariationalPortal = MindMapNode(
            studySetID: studySet.id,
            parentID: mainBranchMathCS.id,
            hasChildMindMap: true,
            title: "变分下界推导与 120Hz 引擎架构 [子脑图]",
            bodyText: "自由能原理视角下的内部生成模型优化：最大化证据下界 ELBO 等价于最小化预测误差与先验复杂度。",
            documentID: doc2.id,
            pageIndex: 1,
            comments: [
                CommentBlock(
                    kind: .latex,
                    content: #"\mathcal{L}(\theta) = \mathbb{E}_{q}[\log p(x,z)] - \mathbb{E}_{q}[\log q(z|x)]"#
                ),
                CommentBlock(
                    kind: .markdown,
                    content: "点击进入 **子脑图** 查看：`ELBO 梯度估计`、`Apple Vision 离线公式识别` 与 `2D R-Tree 120Hz 视口裁剪` 三大底层专题。"
                )
            ],
            tags: ["变分推断", "ELBO", "子脑图"],
            colorIndex: 5,
            width: 266,
            height: 154,
            sortOrder: 1
        )

        // Card C3: Native ProMotion Architecture Summary on Main Canvas (Color 15: Slate Steel)
        let cardEnginePerf = MindMapNode(
            studySetID: studySet.id,
            parentID: mainBranchMathCS.id,
            title: "纯原生架构：SQLite WAL/FTS5 + Metal 120Hz",
            bodyText: "零 WebView 壳：CoreText 原生数学公式排版 + FTS5 毫秒级混合检索 + Unix Socket 实时双向脉冲跳转。",
            documentID: doc2.id,
            pageIndex: 2,
            comments: [
                CommentBlock(
                    kind: .markdown,
                    content: "- **全文与卡片联搜**：`⌘K` 毫秒级跨书定位\n- **5 套护眼主题**：`⇧⌘T` `<1ms` 无闪烁瞬切"
                )
            ],
            tags: ["120Hz", "SQLite_FTS5", "原生架构"],
            colorIndex: 15,
            width: 264,
            height: 132,
            sortOrder: 2
        )

        // ==================== Sub-MindMap Nodes (childMindMapOwnerID == cardVariationalPortal.id) ====================
        let subNodeELBO = MindMapNode(
            studySetID: studySet.id,
            parentID: cardVariationalPortal.id,
            childMindMapOwnerID: cardVariationalPortal.id,
            title: "1. 重参数化梯度与期望对数联合似然",
            bodyText: "通过重参数化技巧 z = g_φ(ε, x) 实现低方差蒙特卡洛梯度估计，对应精读中用「结构化抽象」压缩零散样本。",
            documentID: doc1.id,
            pageIndex: 2,
            comments: [
                CommentBlock(
                    kind: .latex,
                    content: #"\nabla_{\theta} \mathcal{L}(\theta) = \mathbb{E}_{q}[\nabla_{\theta} \log p_{\theta}(x,z)]"#
                )
            ],
            tags: ["ELBO", "变分推断"],
            colorIndex: 5,
            x: 410,
            y: 90,
            width: 262,
            height: 136,
            sortOrder: 0
        )

        let subNodeRTree = MindMapNode(
            studySetID: studySet.id,
            parentID: cardVariationalPortal.id,
            childMindMapOwnerID: cardVariationalPortal.id,
            title: "2. 2D R-Tree 空间索引与三级 LOD 渲染",
            bodyText: "当画布规模达 {{c1::2000+}} 节点时，AABB 包围盒裁剪保证每帧仅光栅化视口内可见卡片，稳守 8.33ms 帧预算。",
            documentID: doc2.id,
            pageIndex: 0,
            comments: [
                CommentBlock(
                    kind: .latex,
                    content: #"T_{\text{frame}} = \sum_{i \in \mathcal{V}_{\text{RTree}}} c_i \le 8.33\,\text{ms}"#
                )
            ],
            tags: ["RTree", "120Hz"],
            colorIndex: 8,
            x: 410,
            y: 254,
            width: 262,
            height: 136,
            sortOrder: 1
        )

        let subNodeVisionOCR = MindMapNode(
            studySetID: studySet.id,
            parentID: cardVariationalPortal.id,
            childMindMapOwnerID: cardVariationalPortal.id,
            title: "3. Apple Vision 离线中英混排高精度 OCR",
            bodyText: "基于 VNRecognizeTextRequest (.accurate) 本地神经网络推理，扫描版 PDF 框选即转可检索、可挖空文本。",
            documentID: doc2.id,
            pageIndex: 1,
            tags: ["离线OCR", "Vision"],
            colorIndex: 10,
            x: 410,
            y: 418,
            width: 262,
            height: 112,
            sortOrder: 2
        )

        // Wire bidirectional linkedNodeIDs for CrossLinks
        cardFluency.linkedNodeIDs = [cardParaphrase.id]
        cardParaphrase.linkedNodeIDs = [cardFluency.id]
        cardActiveRecall.linkedNodeIDs = [cardFSRSModel.id]
        cardFSRSModel.linkedNodeIDs = [cardActiveRecall.id]

        // Assemble all 15 main-canvas nodes + 3 sub-mindmap nodes = 18 cards covering all 16 colors (0...15)
        let mainCanvasRawNodes: [MindMapNode] = [
            rootNode,
            branchIllusion,
            cardHarvard,
            cardFluency,
            cardEbbinghaus,
            cardActiveRecall,
            cardCitation,
            branchDeconstruct,
            cardAtomic,
            cardDualEntry,
            cardParaphrase,
            cardFourSteps,
            mainBranchMathCS,
            cardFSRSModel,
            cardVariationalPortal,
            cardEnginePerf
        ]
        // Total: 16 main-canvas nodes (colors 0...15 every single swatch!) + 3 sub-mindmap nodes = 19 cards!
        let laidOutMainNodes = MindMapEngineServices.computeLayout(
            style: .treeRight,
            nodes: mainCanvasRawNodes,
            origin: CGPoint(x: 84, y: 80)
        )
        nodes = laidOutMainNodes + [subNodeELBO, subNodeRTree, subNodeVisionOCR]

        // 5. Build 1 MindMapFrame around the Cognitive Illusion & Active Recall empirical cluster
        let framedIDs: [String] = [
            cardHarvard.id,
            cardFluency.id,
            cardEbbinghaus.id,
            cardActiveRecall.id
        ]
        let framedNodes = laidOutMainNodes.filter { framedIDs.contains($0.id) }
        let frameCG: CGRect
        if let firstRect = framedNodes.first?.frameRect {
            frameCG = framedNodes.dropFirst().reduce(firstRect) { $0.union($1.frameRect) }.insetBy(dx: -24, dy: -38)
        } else {
            frameCG = CGRect(x: 660, y: 70, width: 310, height: 560)
        }
        let knowledgeFrame = MindMapFrame(
            studySetID: studySet.id,
            title: "认知心理学实证：从流畅性错觉到主动回忆",
            nodeIDs: framedIDs,
            rect: CodableRect(frameCG),
            colorIndex: 2
        )

        // 6. Build 2 CrossLinks (Cross-Branch Bezier Associative Links)
        let crossLink1 = CrossLink(
            studySetID: studySet.id,
            sourceNodeID: cardFluency.id,
            targetNodeID: cardParaphrase.id,
            label: "用主动重述破除认字错觉",
            colorIndex: 1,
            style: .curvedArrow,
            controlOffset: CodablePoint(x: 110, y: -48)
        )
        let crossLink2 = CrossLink(
            studySetID: studySet.id,
            sourceNodeID: cardActiveRecall.id,
            targetNodeID: cardFSRSModel.id,
            label: "合意提取难度放大记忆稳定性 S",
            colorIndex: 8,
            style: .bidirectional,
            controlOffset: CodablePoint(x: 124, y: 54)
        )

        // 7. Seed Subtle PDF Page Annotations
        let annotation1 = PageAnnotation(
            studySetID: studySet.id,
            documentID: doc1.id,
            pageIndex: 0,
            kind: .rect,
            rect: CodableRect(x: 68, y: 496, width: 458, height: 128),
            colorIndex: 0,
            lineWidth: 2.0,
            opacity: 0.85,
            linkedNodeID: cardHarvard.id
        )
        let annotation2 = PageAnnotation(
            studySetID: studySet.id,
            documentID: doc2.id,
            pageIndex: 2,
            kind: .rect,
            rect: CodableRect(x: 70, y: 526, width: 452, height: 38),
            colorIndex: 13,
            lineWidth: 2.0,
            opacity: 0.85,
            linkedNodeID: cardFourSteps.id
        )

        // Companion StudySets so Root Shelf & Folders showcase authentic Morandi covers & multiple Review Decks
        let companionRootSet = StudySet(
            id: "A6000001-0000-4000-8000-000000000002",
            title: "形式化变分推断与记忆建模",
            documentIDs: [csDoc?.id, doc1.id].compactMap { $0 },
            activeDocumentID: csDoc?.id ?? doc1.id,
            layoutStyle: .treeRight,
            splitOrientation: .leftDocRightMap,
            splitRatio: 0.50,
            viewMode: .splitDocAndMindMap,
            folderID: nil,
            tags: ["变分推断", "LaTeX公式"],
            createdAt: now.addingTimeInterval(-9 * 86400),
            updatedAt: now.addingTimeInterval(-3600)
        )
        let companionRootRoot = MindMapNode(
            studySetID: companionRootSet.id,
            parentID: nil,
            title: "注意力寻址与记忆稳定性动力学",
            bodyText: "结合 Scaled Dot-Product Attention 与 FSRS 双组件记忆模型构建结构化长期记忆。",
            documentID: csDoc?.id ?? doc1.id,
            pageIndex: 0,
            tags: ["FSRS"],
            colorIndex: 2,
            x: 96,
            y: 160,
            width: 256,
            height: 104,
            sortOrder: 0
        )
        let companionRootChild = MindMapNode(
            studySetID: companionRootSet.id,
            parentID: companionRootRoot.id,
            title: "最优检索时机：R ≈ {{c1::90%}}",
            bodyText: "在遗忘临界点前执行主动检索可最大化稳定性增益 S'/S。",
            documentID: csDoc?.id ?? doc1.id,
            pageIndex: 1,
            tags: ["间隔重复"],
            colorIndex: 0,
            x: 410,
            y: 160,
            width: 248,
            height: 98,
            sortOrder: 0
        )

        let thirdRootSet = StudySet(
            id: "A6000002-0000-4000-8000-000000000002",
            title: "精读四步法：从划线到知识树",
            documentIDs: [doc2.id],
            activeDocumentID: doc2.id,
            layoutStyle: .treeRight,
            splitOrientation: .leftDocRightMap,
            splitRatio: 0.50,
            viewMode: .splitDocAndMindMap,
            folderID: nil,
            tags: ["卡片精读", "知识拆解"],
            createdAt: now.addingTimeInterval(-5 * 86400),
            updatedAt: now.addingTimeInterval(-5400)
        )
        let thirdRootNode = MindMapNode(
            studySetID: thirdRootSet.id,
            parentID: nil,
            title: "切出来 → 换说法 → 长出来 → 放进去",
            bodyText: "以卡片为原子知识单元，构建可拖拽、可合并、可回源的动态知识网络。",
            documentID: doc2.id,
            pageIndex: 0,
            colorIndex: 1,
            x: 96,
            y: 160,
            width: 258,
            height: 98,
            sortOrder: 0
        )

        let folderStudySet = StudySet(
            id: "A6000003-0000-4000-8000-000000000005",
            title: "精读方法论：卡片拆解实战",
            documentIDs: [doc2.id],
            activeDocumentID: doc2.id,
            layoutStyle: .treeRight,
            splitOrientation: .leftDocRightMap,
            splitRatio: 0.50,
            viewMode: .splitDocAndMindMap,
            folderID: methodologyFolder.id,
            tags: ["卡片精读"],
            createdAt: now.addingTimeInterval(-6 * 86400),
            updatedAt: now.addingTimeInterval(-7200)
        )
        let folderRootNode = MindMapNode(
            studySetID: folderStudySet.id,
            parentID: nil,
            title: "双源入口：正文摘录 + 页边留白",
            bodyText: "将线性章节拆解为可拖拽、可回源的脑图树节点。",
            documentID: doc2.id,
            pageIndex: 0,
            colorIndex: 3,
            x: 96,
            y: 160,
            width: 256,
            height: 96,
            sortOrder: 0
        )

        // Assign distinct official Morandi hardcover colors (0=天蓝, 1=柔雾粉, 2=鼠尾草绿, 3=淡雅紫)
        UserDefaults.standard.set(0, forKey: "mn4.studySet.coverPaletteIndex.\(studySet.id)")
        UserDefaults.standard.set(1, forKey: "mn4.studySet.coverPaletteIndex.\(companionRootSet.id)")
        UserDefaults.standard.set(2, forKey: "mn4.studySet.coverPaletteIndex.\(thirdRootSet.id)")
        UserDefaults.standard.set(3, forKey: "mn4.studySet.coverPaletteIndex.\(folderStudySet.id)")

        // Persist StudySet, Excerpts, Annotations, Nodes, Frame, and CrossLinks atomically
        try? db.inTransaction {
            try db.upsertStudySet(studySet)
            try db.upsertStudySet(companionRootSet)
            try db.upsertStudySet(thirdRootSet)
            try db.upsertStudySet(folderStudySet)
            for ex in excerpts {
                try db.upsertExcerpt(ex)
            }
            try db.upsertAnnotation(annotation1)
            try db.upsertAnnotation(annotation2)
            for node in nodes {
                try db.upsertNode(node)
            }
            try db.upsertNode(companionRootRoot)
            try db.upsertNode(companionRootChild)
            try db.upsertNode(thirdRootNode)
            try db.upsertNode(folderRootNode)
            try db.upsertFrame(knowledgeFrame)
            try db.upsertCrossLink(crossLink1)
            try db.upsertCrossLink(crossLink2)
        }

        // 8. Auto-Generate FSRS Flashcards & Seed 14-Day ReviewLog Heatmap History
        let generatedCards = (try? ReviewEngineServices.generateFlashcards(
            studySetID: studySet.id,
            deckName: studySet.title,
            database: db
        )) ?? []
        _ = try? ReviewEngineServices.generateFlashcards(
            studySetID: companionRootSet.id,
            deckName: companionRootSet.title,
            database: db
        )

        if !generatedCards.isEmpty {
            seedSimulated14DayReviewHistory(
                cards: generatedCards,
                studySetID: studySet.id,
                now: now,
                database: db
            )
        }

        // 9. Refresh Workspace Store (start cleanly in Main Library like MarginNote 4 unless AEXUS_AUTO_OPEN_SEED=1)
        store.reloadAll()
        if ProcessInfo.processInfo.environment["AEXUS_AUTO_OPEN_SEED"] == "1" {
            store.openStudySet(studySet)
            store.focusedNodeID = rootNode.id
            store.selectedNodeIDs = []
        }
    }

    // MARK: - 14-Day Simulated FSRS v5 Review Logs & Due Queue Balancing

    private static func seedSimulated14DayReviewHistory(
        cards: [Flashcard],
        studySetID: String,
        now: Date,
        database: MarginDatabase
    ) {
        var mutableCards = cards
        var generatedLogs: [ReviewLog] = []
        let calendar = Calendar.current

        // Deterministic daily review counts & rating patterns across the past 14 days (-13 ... 0)
        let dailySessionCounts = [3, 4, 2, 5, 3, 4, 6, 3, 5, 4, 3, 5, 4, 4]
        let ratingCycle: [ReviewRating] = [.good, .easy, .good, .hard, .good, .good, .again, .good, .easy, .good]

        var rollingCursor = 0
        for offsetIndex in 0..<14 {
            let daysAgo = 13 - offsetIndex
            let baseDay = calendar.date(byAdding: .day, value: -daysAgo, to: now) ?? now.addingTimeInterval(Double(-daysAgo) * 86400)
            let countForDay = dailySessionCounts[offsetIndex]

            for slot in 0..<countForDay {
                let cardIdx = (rollingCursor + slot) % mutableCards.count
                let rating = ratingCycle[(rollingCursor + slot * 3) % ratingCycle.count]
                let reviewTime = baseDay.addingTimeInterval(Double(-3600 + slot * 420))

                var cardToReview = mutableCards[cardIdx]
                if cardToReview.lastReviewedAt == nil {
                    cardToReview.createdAt = reviewTime.addingTimeInterval(-7200)
                }

                var (updatedCard, log) = ReviewEngineServices.scheduleReview(
                    card: cardToReview,
                    rating: rating,
                    algorithm: .fsrs,
                    now: reviewTime
                )
                log.durationMs = 1800 + ((rollingCursor + slot) % 7) * 650
                mutableCards[cardIdx] = updatedCard
                generatedLogs.append(log)
            }
            rollingCursor += countForDay
        }

        // Ensure ~5 high-value cards (including Cloze & LaTeX cards) are immediately due for live Review Mode demo
        for idx in 0..<min(5, mutableCards.count) {
            mutableCards[idx].dueAt = now.addingTimeInterval(Double(-idx * 600))
        }

        try? database.inTransaction {
            for card in mutableCards {
                try database.upsertFlashcard(card)
            }
            for log in generatedLogs {
                try database.insertReviewLog(log)
            }
        }
    }

    // MARK: - Native CoreGraphics Sample PDF Generator

    private static func ensureSamplePDF(
        destinationURL: URL,
        title: String,
        pages: [(String, String)]
    ) -> URL {
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        let exists = fm.fileExists(atPath: destinationURL.path, isDirectory: &isDirectory)
        let isEmptyFile: Bool = {
            guard exists && !isDirectory.boolValue else { return false }
            let attrs = try? fm.attributesOfItem(atPath: destinationURL.path)
            return ((attrs?[.size] as? NSNumber)?.int64Value ?? 0) == 0
        }()
        if !exists || isDirectory.boolValue || isEmptyFile {
            if exists {
                try? fm.removeItem(at: destinationURL)
            }
            synthesizeFallbackPDF(at: destinationURL, title: title, pages: pages)
        }
        return destinationURL
    }

    private static func synthesizeFallbackPDF(
        at url: URL,
        title: String,
        pages: [(String, String)]
    ) {
        let pageRect = CGRect(x: 0, y: 0, width: 595.28, height: 841.89)
        guard let consumer = CGDataConsumer(url: url as CFURL),
              var mediaBox = Optional(pageRect),
              let ctx = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else { return }

        let lightPalette = MarginTokens.palette(for: .lightWhite)
        let inkColor = MarginTokens.readerPaperInk(for: .lightWhite).nsColor
        let mutedColor = lightPalette.mutedText.nsColor
        let secondaryColor = lightPalette.secondaryText.nsColor

        for (idx, (heading, body)) in pages.enumerated() {
            ctx.beginPDFPage(nil)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
            MarginTokens.readerPaperBackground(for: .lightWhite).nsColor.setFill()
            pageRect.fill()

            // Top running header & crisp rule
            let headerAttr: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 10.5, weight: .medium),
                .foregroundColor: mutedColor
            ]
            ("AEXUS READER · \(title)" as NSString).draw(
                in: NSRect(x: 64, y: 786, width: 390, height: 18),
                withAttributes: headerAttr
            )
            let pageLabelStyle = NSMutableParagraphStyle()
            pageLabelStyle.alignment = .right
            let pageAttr: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .medium),
                .foregroundColor: mutedColor,
                .paragraphStyle: pageLabelStyle
            ]
            ("P. \(idx + 1) / \(pages.count)" as NSString).draw(
                in: NSRect(x: 454, y: 786, width: 77, height: 18),
                withAttributes: pageAttr
            )
            ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.10).cgColor)
            ctx.setLineWidth(0.75)
            ctx.move(to: CGPoint(x: 64, y: 778))
            ctx.addLine(to: CGPoint(x: 531, y: 778))
            ctx.strokePath()

            // Section Title
            let titleStyle = NSMutableParagraphStyle()
            titleStyle.lineSpacing = 4
            let titleAttr: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 21, weight: .bold),
                .foregroundColor: inkColor,
                .paragraphStyle: titleStyle
            ]
            (heading as NSString).draw(
                in: NSRect(x: 64, y: 716, width: 467, height: 48),
                withAttributes: titleAttr
            )

            // Subtle accent bar under heading
            ctx.setFillColor(NSColor.systemBlue.withAlphaComponent(0.75).cgColor)
            ctx.fill(CGRect(x: 64, y: 706, width: 36, height: 3))

            // Multi-paragraph body typography
            let bodyStyle = NSMutableParagraphStyle()
            bodyStyle.lineSpacing = 7.5
            bodyStyle.paragraphSpacing = 14
            bodyStyle.lineBreakMode = .byWordWrapping
            let bodyAttr: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 13.5, weight: .regular),
                .foregroundColor: secondaryColor,
                .paragraphStyle: bodyStyle
            ]
            (body as NSString).draw(
                in: NSRect(x: 64, y: 170, width: 467, height: 516),
                withAttributes: bodyAttr
            )

            // Bottom subtle callout bar
            let calloutRect = CGRect(x: 64, y: 92, width: 467, height: 56)
            let calloutPath = CGPath(roundedRect: calloutRect, cornerWidth: 8, cornerHeight: 8, transform: nil)
            ctx.setFillColor(NSColor.black.withAlphaComponent(0.035).cgColor)
            ctx.addPath(calloutPath)
            ctx.fillPath()
            ctx.setFillColor(NSColor.systemBlue.withAlphaComponent(0.65).cgColor)
            ctx.fill(CGRect(x: 64, y: 98, width: 3, height: 44))

            let tipAttr: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 11, weight: .medium),
                .foregroundColor: mutedColor,
                .paragraphStyle: bodyStyle
            ]
            ("精读提示：拖拽划选正文即可即时摘录到右侧脑图；选中关键词一键生成挖空卡片并加入 FSRS v5 复习。" as NSString).draw(
                in: NSRect(x: 78, y: 99, width: 442, height: 40),
                withAttributes: tipAttr
            )

            // Footer rule & page number
            ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.08).cgColor)
            ctx.setLineWidth(0.5)
            ctx.move(to: CGPoint(x: 64, y: 66))
            ctx.addLine(to: CGPoint(x: 531, y: 66))
            ctx.strokePath()
            ("— \(idx + 1) —" as NSString).draw(
                in: NSRect(x: 260, y: 42, width: 75, height: 16),
                withAttributes: headerAttr
            )

            NSGraphicsContext.restoreGraphicsState()
            ctx.endPDFPage()
        }
        ctx.closePDF()
    }
}
