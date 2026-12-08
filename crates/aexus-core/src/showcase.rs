use crate::db::AexusDatabase;
use crate::models::*;
use crate::versions::save_study_version;
use aexus_mind::{Boundary, Relationship, Sheet, Skeleton, Topic, Workbook};
use aexus_review::{Flashcard, FlashcardQuestionMode};
use anyhow::Result;
use std::path::Path;

/// Seeds a rich, realistic cognitive-science demonstration library when the database is completely empty,
/// generating real multi-page vector PDFs, Markdown docs, excerpts, multi-skeleton mind map with
/// boundaries & relationships, FSRS v5 cloze flashcards, and an initial notebook version snapshot.
pub fn seed_demo_workspace_if_empty(db: &AexusDatabase) -> Result<bool> {
    if !db.list_documents(true)?.is_empty() || !db.list_study_sets(true)?.is_empty() {
        return Ok(false);
    }

    // Folders
    let f_cog = CategoryFolder::new("认知科学与精读", None);
    let f_sys = CategoryFolder::new("计算机系统与算法", None);
    db.upsert_folder(&f_cog)?;
    db.upsert_folder(&f_sys)?;

    // Generate real readable multi-page sample PDFs and Markdown documents in ManagedDocuments
    let doc1 = create_sample_pdf_doc(
        db,
        "01_主动精读与认知重构指南",
        Some(f_cog.id.clone()),
        vec!["认知科学".into(), "主动回忆".into(), "FSRS".into()],
        &[
            (
                "AEXUS READER · 认知科学与深度精读导论",
                "Active Reading & Cognitive Restructuring Guide (Deslauriers 2019) - Page 1",
                &[
                    "1. Illusion of Competence: Passive re-reading creates a strong fluency trap without building independent retrieval pathways in long-term memory.",
                    "2. Excerpt Chunking & Atomic Cards: Harvard physics experiments (Deslauriers et al., 2019) showed active-learning cohorts scored nearly one standard deviation higher on objective tests.",
                    "3. Desirable Difficulties & FSRS v5: Ebbinghaus forgetting curve and Bjork's Desirable Difficulties show that effortful retrieval yields maximal stability growth S' = f(D, S, R, G).",
                    "4. Power-Law Retention: R(t, S) = (1 + 19/81 * t / S)^(-0.5), where S is the stability interval in days at 90% target retrievability.",
                    "5. Bidirectional Split Workbench: Every excerpt stays anchored to source coordinates while flowing seamlessly into multi-skeleton mind maps, Live Code, and FSRS flashcards.",
                ],
            ),
            (
                "AEXUS READER · 知识树重构与跨文档综合",
                "Structural Synthesis & Cross-Source Integration - Page 2",
                &[
                    "1. Hierarchical Restructuring: Converting linear paragraphs into 23 structural skeletons (Tree, Mind Map, Logic, Fishbone, Org Chart, Timeline, Matrix) reveals hidden causality.",
                    "2. Extended Margin Notes: Attach equations, commentary, and freehand strokes directly beside dense proofs without cluttering the original page.",
                    "3. Page Folding & Virtual Reorganization: Collapse secondary derivations and assemble cross-book virtual reading flows for exam or paper synthesis.",
                ],
            ),
            (
                "AEXUS READER · FSRS v5 间隔重复与数据主权",
                "FSRS v5 Spaced Repetition & Local-First Data Sovereignty - Page 3",
                &[
                    "1. Progressive Cloze Recall: Wrap key mechanisms in {{c1::Active Recall}} markers and test recall before revealing context or jumping back to source PDF page.",
                    "2. Four-Grade Dynamic Calibration: Again (1m), Hard (5m), Good (10m), Easy (16d) adapt difficulty D and stability S across hundreds of review cycles.",
                    "3. Open Formats & Local Backups: Standard SQLite WAL + FTS5, .xmind workbooks, Anki .apkg decks, and verified .aexusbackup snapshots keep 100% ownership on your macOS and Windows devices.",
                ],
            ),
        ],
    )?;

    let doc2 = create_sample_pdf_doc(
        db,
        "02_FSRS 间隔重复与知识网络",
        Some(f_cog.id.clone()),
        vec!["FSRS".into(), "公式".into()],
        &[
            (
                "AEXUS READER · FSRS v5 数学推导",
                "FSRS v5 Three-Component Memory Model (D, S, R) - Page 1",
                &[
                    "1. Retrievability R(t, S) = (1 + 19/81 * t / S)^(-0.5) drops smoothly from 1.0 to 0.90 when elapsed time t equals stability S.",
                    "2. Difficulty D in [1, 10] updates with damped mean reversion toward D0(Easy) so hard cards stabilize without runaway drift.",
                    "3. Same-Day Short-Term Stability: S'_short = S * exp(w17 * (G - 3 + w18)) calibrates learning steps accurately.",
                ],
            ),
            (
                "AEXUS READER · 复习策略与热力图统计",
                "Optimal Retention Tuning & Long-Term Consolidation - Page 2",
                &[
                    "1. Setting desiredRetention = 0.90 balances daily review workload against long-term mastery.",
                    "2. Post-lapse stability preserves partial memory traces instead of resetting stability to zero.",
                ],
            ),
        ],
    )?;

    let doc3 = create_sample_markdown_doc(
        db,
        "03_间隔效应与 FSRS 核心推演",
        Some(f_cog.id.clone()),
        vec!["FSRS".into(), "主动回忆".into(), "公式".into()],
        "# 间隔效应与 FSRS v5 核心推演\n\n## 一、三变量记忆动力学模型 (DSR)\n\n主动提取（Active Recall）通过适度检索困难强化记忆稳定性 $S$，抑制知觉流畅性错觉。\n\n- **稳定性 $S$**：可提取性 $R$ 从 100% 衰减至 90% 所需的天数。\n- **难度 $D \\in [1, 10]$**：反映知识节点内在抽象复杂度与干扰强度。\n- **可提取性 $R(t, S)$**：遵循幂律遗忘曲线\n\n$$R(t, S) = \\left(1 + \\frac{19}{81} \\cdot \\frac{t}{S}\\right)^{-0.5}$$\n\n## 二、四档评分与动态校准\n\n1. **重来 (Again)**：触发遗忘后稳定性 $S'_f$，进入重学队列；\n2. **困难 (Hard)**：乘以困难惩罚系数 $w_{15} = 0.2315$；\n3. **良好 (Good)**：按标准增长率扩展间隔；\n4. **简单 (Easy)**：乘以简单奖励系数 $w_{16} = 2.9898$，显著拉长周期。\n",
    )?;

    let doc4 = create_sample_markdown_doc(
        db,
        "04_分布式一致性与 Raft 共识精读",
        Some(f_sys.id.clone()),
        vec!["分布式系统".into(), "Raft".into()],
        "# 分布式一致性与 Raft 共识精读\n\n## 1. 可理解性优先的共识分解\n\nRaft 将共识问题拆分为三个相对独立的子问题：\n- **Leader Election（领导者选举）**：任期 Term 单调递增 + 随机化选举超时打破平票；\n- **Log Replication（日志复制）**：Leader 接收客户端命令并向多数派 AppendEntries；\n- **Safety（安全性约束）**：选举限制确保新 Leader 必然包含所有已提交日志条目。\n",
    )?;

    // Study Set 1: Active Reading & Cognitive Restructuring (mirrors Docs/images/hero-study-split.png)
    let mut study1 = StudySet::new(
        "主动精读与认知重构",
        vec![doc1.id.clone(), doc2.id.clone(), doc3.id.clone()],
    );
    study1.folder_id = Some(f_cog.id.clone());
    study1.tags = vec!["认知科学".into(), "FSRS".into(), "主动回忆".into()];
    study1.split_orientation = SplitOrientation::LeftMapRightDoc;
    study1.split_ratio = 0.52;
    db.upsert_study_set(&study1)?;

    // Study Set 2: Distributed Systems (slightly older timestamp so primary study set deterministically sorts first)
    let mut study2 = StudySet::new("分布式系统与共识机制精读", vec![doc4.id.clone()]);
    study2.folder_id = Some(f_sys.id.clone());
    study2.tags = vec!["分布式系统".into(), "Raft".into()];
    study2.updated_at = study1.updated_at - 1000.0;
    db.upsert_study_set(&study2)?;

    // Excerpts on doc1 page 0 (green & blue highlights matching hero-study-split.png)
    let mut ex1 = Excerpt::new(
        &study1.id,
        &doc1.id,
        0,
        "2019 年哈佛大学物理学实验表明，主动学习组的客观测试成绩比传统名师讲座组高出近一个标准差。把长篇 PDF / EPUB 的核心命题切分为原子卡片，并在页边与脑图中重构逻辑，是突破流畅性陷阱的关键。",
        1, // Light Green
    );
    ex1.rects = vec![CodableRect {
        x: 0.08,
        y: 0.30,
        width: 0.84,
        height: 0.075,
        is_normalized: true,
    }];
    ex1.tags = vec!["哈佛实验".into(), "重点".into()];

    let mut ex2 = Excerpt::new(
        &study1.id,
        &doc1.id,
        0,
        "艾宾浩斯遗忘曲线与 Bjork「{{c1::合意困难}}」(Desirable Difficulties) 揭示，检索练习越适度吃力，长时记忆稳定性 S 的边际增益越显著。",
        2, // Light Blue
    );
    ex2.rects = vec![CodableRect {
        x: 0.08,
        y: 0.42,
        width: 0.84,
        height: 0.075,
        is_normalized: true,
    }];
    ex2.tags = vec!["FSRS".into(), "公式".into()];

    // Build rich Tree Mind Map matching hero-study-split.png
    let mut t1 = Topic::new("一、流畅性错觉与主动学习实证");
    t1.labels = vec!["哈佛实验".into(), "重点".into()];
    t1.notes = ex1.text.clone();
    t1.style.fill = Some("#52B762".into());
    t1.style.border = Some("#3B994B".into());
    t1.style.text_color = Some("#102A14".into());
    t1.set_source_metadata(Some(&ex1.id), Some(&doc1.id), Some(0), Some(1));

    let mut t2_child = Topic::new("四档评分动态校准下次复习");
    t2_child.notes = "重来 (1) · 困难 (2) · 良好 (3) · 简单 (4)".into();
    t2_child.style.border = Some("#E07A7A".into());
    t2_child.set_source_metadata(None, Some(&doc1.id), Some(2), Some(3));

    let mut t2 = Topic::with_children("二、合意困难与 FSRS 稳定性演化", vec![t2_child]);
    t2.labels = vec!["FSRS".into(), "公式".into()];
    t2.notes = ex2.text.clone();
    t2.equation = Some("R(t, S) = (1 + 19/81 \\cdot t / S)^{-0.5}".into());
    t2.style.fill = Some("#5693E3".into());
    t2.style.border = Some("#3A74C4".into());
    t2.style.text_color = Some("#0E1D33".into());
    t2.set_source_metadata(Some(&ex2.id), Some(&doc1.id), Some(0), Some(2));

    let mut t3 = Topic::new("三、卡片树状重构与跨源综合");
    t3.labels = vec!["结构化".into(), "脑图框".into()];
    t3.notes = "跨多份 PDF / EPUB / Markdown 抽取原子命题并重组为 23 种结构骨架。".into();
    t3.style.fill = Some("#AD7FD1".into());
    t3.style.border = Some("#8D5FB3".into());
    t3.style.text_color = Some("#1E1229".into());
    t3.set_source_metadata(None, Some(&doc1.id), Some(1), Some(15));

    ex1.linked_node_id = Some(t1.id.clone());
    ex2.linked_node_id = Some(t2.id.clone());
    db.upsert_excerpt(&ex1)?;
    db.upsert_excerpt(&ex2)?;

    let mut branch = Topic::with_children(
        "认知科学与主动精读体系",
        vec![t1.clone(), t2.clone(), t3],
    );
    branch.style.border = Some("#E07A7A".into());

    let mut root = Topic::with_children("主动精读与认知重构", vec![branch]);
    root.style.font_size = Some(20.0);
    root.style.fill = Some("#1E304B".into());
    root.style.border = Some("#458FF4".into());
    root.style.text_color = Some("#FFFFFF".into());

    let mut sheet = Sheet::new("主动精读与认知重构", root);
    sheet.skeleton = Skeleton::Tree;
    sheet.theme = "classic".into();
    sheet
        .boundaries
        .push(Boundary::new(vec![t1.id.clone(), t2.id.clone()], "核心机制实证组"));
    sheet
        .relationships
        .push(Relationship::new(t1.id.clone(), t2.id.clone(), "机制印证"));

    let mut sheet2 = Sheet::blank_mind_map("一、流畅性错觉与主动学习实证", "知觉流畅性错觉拆解");
    sheet2.skeleton = Skeleton::Mindmap;

    db.save_study_workbook(&study1.id, &Workbook::new(vec![sheet, sheet2]), None)?;

    // Raft workbook
    let raft_sheet = Sheet::blank_mind_map("Raft 共识架构", "Raft 分布式共识算法");
    db.save_study_workbook(&study2.id, &Workbook::single_sheet(raft_sheet), None)?;

    // Seed FSRS v5 Flashcards (including cloze + LaTeX + source page link matching review-fsrs.png)
    let mut c1 = Flashcard::new(
        &study1.id,
        &study1.title,
        "二、合意困难与 FSRS 稳定性演化",
        "艾宾浩斯遗忘曲线与 Bjork「{{c1::合意困难}}」(Desirable Difficulties)：检索练习越适度吃力，长时记忆稳定性 S 增长越显著。",
        "R(t, S) = (1 + 19/81 · t / S)^(-0.5)，三变量模型 (D, S, R) 动态调度最佳复习间隔。",
    );
    c1.question_mode = FlashcardQuestionMode::Cloze;
    c1.cloze_markup = "艾宾浩斯遗忘曲线与 Bjork「{{c1::合意困难}}」(Desirable Difficulties)：检索练习越适度吃力，长时记忆稳定性 S 增长越显著。\n\n$R(t, S) = (1 + F \\cdot t / S)^C$".into();
    c1.source_node_id = Some(t2.id.clone());
    c1.source_excerpt_id = Some(ex2.id.clone());
    c1.document_id = Some(doc1.id.clone());
    c1.page_index = Some(0);
    c1.tags = vec!["FSRS".into(), "公式".into(), "记忆模型".into()];
    c1.color_index = 2;
    db.upsert_flashcard(&c1)?;

    let mut c2 = Flashcard::new(
        &study1.id,
        &study1.title,
        "一、流畅性错觉与主动学习实证",
        "2019 年哈佛大学物理学实验表明，主动学习组的客观测试成绩比传统讲座组高出多少？",
        "高出近一个标准差（Deslauriers et al., PNAS 2019），关键在于通过{{c1::摘录切分}}与{{c2::主动提取}}建立独立记忆通路。",
    );
    c2.question_mode = FlashcardQuestionMode::Cloze;
    c2.cloze_markup = "2019 年哈佛大学物理学实验表明，主动学习组比传统讲座组高出近{{c1::一个标准差}}，突破{{c2::知觉流畅性错觉}}。".into();
    c2.source_node_id = Some(t1.id);
    c2.source_excerpt_id = Some(ex1.id);
    c2.document_id = Some(doc1.id.clone());
    c2.page_index = Some(0);
    c2.tags = vec!["哈佛实验".into(), "主动回忆".into()];
    c2.color_index = 1;
    db.upsert_flashcard(&c2)?;

    let mut c3 = Flashcard::new(
        &study1.id,
        &study1.title,
        "FSRS v5 幂律遗忘曲线",
        "请写出 FSRS v5 在目标保留率 90% 时的幂律遗忘公式。",
        "$R(t, S) = (1 + \\frac{19}{81} \\cdot \\frac{t}{S})^{-0.5}$，当 $t = S$ 时 $R(S, S) = 0.90$。",
    );
    c3.document_id = Some(doc2.id.clone());
    c3.page_index = Some(0);
    c3.tags = vec!["FSRS".into(), "公式".into()];
    c3.color_index = 0;
    db.upsert_flashcard(&c3)?;

    // Save initial notebook version snapshot
    let _ = save_study_version(&db, &study1.id, "manual", "初始精读快照 · 完成首轮结构化拆解");

    Ok(true)
}

fn create_sample_pdf_doc(
    db: &AexusDatabase,
    title: &str,
    folder_id: Option<String>,
    tags: Vec<String>,
    pages: &[(&str, &str, &[&str])],
) -> Result<AexusDocument> {
    let doc_id = uuid::Uuid::new_v4().to_string().to_uppercase();
    let dir = db.managed_documents_dir().join(&doc_id);
    std::fs::create_dir_all(&dir)?;
    let pdf_path = dir.join(format!("{title}.pdf"));
    write_sample_text_pdf(&pdf_path, pages)?;
    let size = std::fs::metadata(&pdf_path)?.len() as i64;

    let mut doc = AexusDocument::new(
        title,
        pdf_path.to_string_lossy().to_string(),
        DocumentFormat::Pdf,
        pages.len() as i32,
        size,
    );
    doc.id = doc_id;
    doc.folder_id = folder_id;
    doc.tags = tags;
    doc.custom_toc = Some(
        pages
            .iter()
            .enumerate()
            .map(|(i, (_, heading, _))| TocItem {
                id: format!("toc-{i}"),
                title: (*heading).to_string(),
                page_index: i as i32,
                level: 0,
                children: Vec::new(),
            })
            .collect(),
    );

    let cover_path = db.media_dir().join(format!("cover_{}.png", doc.id));
    if crate::pdf_engine::generate_pdf_cover_thumbnail(&pdf_path, &cover_path).is_ok() {
        doc.cover_image_path = Some(cover_path.to_string_lossy().to_string());
    }
    db.upsert_document(&doc)?;
    for (i, (kicker, heading, paras)) in pages.iter().enumerate() {
        let joined = format!("{kicker}\n{heading}\n{}", paras.join("\n"));
        db.upsert_document_page(&doc.id, i as i32, title, &joined, "")?;
    }
    Ok(doc)
}

fn create_sample_markdown_doc(
    db: &AexusDatabase,
    title: &str,
    folder_id: Option<String>,
    tags: Vec<String>,
    content: &str,
) -> Result<AexusDocument> {
    let doc_id = uuid::Uuid::new_v4().to_string().to_uppercase();
    let dir = db.managed_documents_dir().join(&doc_id);
    std::fs::create_dir_all(&dir)?;
    let md_path = dir.join(format!("{title}.md"));
    std::fs::write(&md_path, content)?;
    let size = content.len() as i64;
    let mut doc = AexusDocument::new(
        title,
        md_path.to_string_lossy().to_string(),
        DocumentFormat::Markdown,
        1,
        size,
    );
    doc.id = doc_id;
    doc.folder_id = folder_id;
    doc.tags = tags;
    db.upsert_document(&doc)?;
    db.upsert_document_page(&doc.id, 0, title, content, "")?;
    Ok(doc)
}

/// Generates a crisp, real vector PDF with standard Helvetica typography (renders cleanly in PDFium on macOS & Windows).
fn write_sample_text_pdf(out_path: &Path, pages: &[(&str, &str, &[&str])]) -> Result<()> {
    use lopdf::{
        content::{Content, Operation},
        dictionary, Document, Object, Stream,
    };

    let mut doc = Document::with_version("1.5");
    let pages_id = doc.new_object_id();
    let font_regular = doc.add_object(dictionary! {
        "Type" => "Font",
        "Subtype" => "Type1",
        "BaseFont" => "Helvetica",
    });
    let font_bold = doc.add_object(dictionary! {
        "Type" => "Font",
        "Subtype" => "Type1",
        "BaseFont" => "Helvetica-Bold",
    });
    let resources_id = doc.add_object(dictionary! {
        "Font" => dictionary! {
            "F1" => font_regular,
            "F2" => font_bold,
        },
    });

    let mut page_ids = Vec::new();
    for (p_idx, (kicker, heading, paras)) in pages.iter().enumerate() {
        let mut ops: Vec<Operation> = Vec::new();

        // Subtle header rule
        ops.push(Operation::new("rg", vec![0.42.into(), 0.45.into(), 0.50.into()]));
        ops.push(Operation::new("BT", vec![]));
        ops.push(Operation::new("Tf", vec!["F1".into(), 9.into()]));
        ops.push(Operation::new("Td", vec![52.into(), 785.into()]));
        ops.push(Operation::new(
            "Tj",
            vec![Object::string_literal(ascii_safe(kicker))],
        ));
        ops.push(Operation::new("ET", vec![]));

        // Page number top-right
        ops.push(Operation::new("BT", vec![]));
        ops.push(Operation::new("Tf", vec!["F1".into(), 9.into()]));
        ops.push(Operation::new("Td", vec![505.into(), 785.into()]));
        ops.push(Operation::new(
            "Tj",
            vec![Object::string_literal(format!("P. {} / {}", p_idx + 1, pages.len()))],
        ));
        ops.push(Operation::new("ET", vec![]));

        // Main title (wrapped cleanly inside page margin)
        ops.push(Operation::new("rg", vec![0.10.into(), 0.11.into(), 0.14.into()]));
        let title_lines = wrap_ascii(&ascii_safe(heading), 56);
        let mut title_y = 748.0;
        for tline in &title_lines {
            ops.push(Operation::new("BT", vec![]));
            ops.push(Operation::new("Tf", vec!["F2".into(), 14.5.into()]));
            ops.push(Operation::new("Td", vec![52.into(), title_y.into()]));
            ops.push(Operation::new(
                "Tj",
                vec![Object::string_literal(tline.clone())],
            ));
            ops.push(Operation::new("ET", vec![]));
            title_y -= 20.0;
        }

        // Accent bar under title
        let rule_y = title_y + 4.0;
        ops.push(Operation::new("rg", vec![0.27.into(), 0.56.into(), 0.96.into()]));
        ops.push(Operation::new("re", vec![52.into(), rule_y.into(), 48.into(), 2.5.into()]));
        ops.push(Operation::new("f", vec![]));

        // Paragraphs wrapped neatly at 74 chars
        ops.push(Operation::new("rg", vec![0.16.into(), 0.18.into(), 0.22.into()]));
        let mut cur_y = rule_y - 32.0;
        for para in *paras {
            for line in wrap_ascii(&ascii_safe(para), 76) {
                ops.push(Operation::new("BT", vec![]));
                ops.push(Operation::new("Tf", vec!["F1".into(), 11.5.into()]));
                ops.push(Operation::new("Td", vec![52.into(), cur_y.into()]));
                ops.push(Operation::new("Tj", vec![Object::string_literal(line)]));
                ops.push(Operation::new("ET", vec![]));
                cur_y -= 18.0;
            }
            cur_y -= 14.0;
        }

        // Formula callout card
        if p_idx == 0 {
            ops.push(Operation::new("rg", vec![0.94.into(), 0.95.into(), 0.97.into()]));
            ops.push(Operation::new("re", vec![52.into(), 310.into(), 490.into(), 52.into()]));
            ops.push(Operation::new("f", vec![]));
            ops.push(Operation::new("rg", vec![0.27.into(), 0.56.into(), 0.96.into()]));
            ops.push(Operation::new("re", vec![52.into(), 310.into(), 4.into(), 52.into()]));
            ops.push(Operation::new("f", vec![]));
            ops.push(Operation::new("rg", vec![0.12.into(), 0.14.into(), 0.18.into()]));
            ops.push(Operation::new("BT", vec![]));
            ops.push(Operation::new("Tf", vec!["F2".into(), 12.into()]));
            ops.push(Operation::new("Td", vec![68.into(), 338.into()]));
            ops.push(Operation::new(
                "Tj",
                vec![Object::string_literal(
                    "R(t, S) = (1 + 19/81 * t / S)^(-0.5)   |   S' = f(D, S, R, G)",
                )],
            ));
            ops.push(Operation::new("ET", vec![]));
            ops.push(Operation::new("rg", vec![0.42.into(), 0.45.into(), 0.50.into()]));
            ops.push(Operation::new("BT", vec![]));
            ops.push(Operation::new("Tf", vec!["F1".into(), 9.5.into()]));
            ops.push(Operation::new("Td", vec![68.into(), 320.into()]));
            ops.push(Operation::new(
                "Tj",
                vec![Object::string_literal(
                    "FSRS v5 Power-Law Forgetting Curve: t = elapsed days, S = stability at 90% retention.",
                )],
            ));
            ops.push(Operation::new("ET", vec![]));
        }

        let content = Content { operations: ops };
        let content_id = doc.add_object(Stream::new(dictionary! {}, content.encode()?));
        let page_id = doc.add_object(dictionary! {
            "Type" => "Page",
            "Parent" => pages_id,
            "Contents" => content_id,
            "Resources" => resources_id,
            "MediaBox" => vec![0.into(), 0.into(), 595.into(), 842.into()],
        });
        page_ids.push(page_id);
    }

    let kids: Vec<Object> = page_ids.iter().map(|&id| Object::Reference(id)).collect();
    doc.objects.insert(
        pages_id,
        Object::Dictionary(dictionary! {
            "Type" => "Pages",
            "Kids" => kids,
            "Count" => pages.len() as i64,
        }),
    );
    let catalog_id = doc.add_object(dictionary! {
        "Type" => "Catalog",
        "Pages" => pages_id,
    });
    doc.trailer.set("Root", catalog_id);
    doc.save(out_path)?;
    Ok(())
}

fn ascii_safe(s: &str) -> String {
    s.chars()
        .map(|c| if c.is_ascii() { c } else { ' ' })
        .collect::<String>()
        .split_whitespace()
        .collect::<Vec<_>>()
        .join(" ")
}

fn wrap_ascii(s: &str, max_cols: usize) -> Vec<String> {
    let mut lines = Vec::new();
    let mut cur = String::new();
    for word in s.split_whitespace() {
        if !cur.is_empty() && cur.len() + 1 + word.len() > max_cols {
            lines.push(cur);
            cur = word.to_string();
        } else {
            if !cur.is_empty() {
                cur.push(' ');
            }
            cur.push_str(word);
        }
    }
    if !cur.is_empty() {
        lines.push(cur);
    }
    lines
}
