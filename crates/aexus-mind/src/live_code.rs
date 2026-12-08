use crate::model::{Sheet, Skeleton, TaskInfo, Topic, Workbook};
use regex::Regex;
use serde::{Deserialize, Serialize};
use std::collections::{HashMap, HashSet};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum LiveCodeFormat {
    Markdown,
    Mermaid,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct LiveCodeResult {
    pub sheet: Sheet,
    pub format: LiveCodeFormat,
    pub warnings: Vec<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct LiveCodeTemplate {
    pub id: &'static str,
    pub name: &'static str,
    pub format: LiveCodeFormat,
    pub code: &'static str,
}

pub const LIVE_CODE_TEMPLATES: &[LiveCodeTemplate] = &[
    LiveCodeTemplate {
        id: "active-reading",
        name: "主动精读与认知重构",
        format: LiveCodeFormat::Markdown,
        code: "---\nskeleton: tree\n---\n\n# 主动精读与认知重构\n\n## 认知科学与主动精读体系\n- 一、流畅性错觉与主动学习实证 (哈佛实验, 重点)\n  > 2019 年哈佛大学物理学实验表明：主动学习组的客观测试成绩比传统讲座组高出近一个标准差。\n- 二、合意困难与 FSRS 稳定性演化 (FSRS, 公式)\n  > $R(t, S) = (1 + \\frac{19}{81} \\cdot t / S)^{-0.5}$\n  - 四档评分动态校准下次复习\n    > 重来 (1) · 困难 (2) · 良好 (3) · 简单 (4)\n- 三、卡片树状重构与跨源综合 (结构化, 脑图框)\n",
    },
    LiveCodeTemplate {
        id: "mermaid-architecture",
        name: "Mermaid 系统架构脑图",
        format: LiveCodeFormat::Mermaid,
        code: "%% skeleton: mindmap\n%% theme: aurora\nmindmap\n  root((Aexus-Reader-cross))\n    Rust 核心引擎\n      SQLite WAL + FTS5\n      PDFium 离屏瓦片\n      FSRS v5 调度器\n    多骨架脑图\n      23 种结构骨架\n      Canvas 2D 高帧率渲染\n      Live Code 双向同步\n    跨平台体验\n      macOS Apple Silicon\n      Windows x64 原生\n",
    },
    LiveCodeTemplate {
        id: "fishbone-rca",
        name: "鱼骨图根因分析",
        format: LiveCodeFormat::Markdown,
        code: "---\nskeleton: fishboneRight\ntheme: classic\n---\n\n# 知识留存率偏低原因\n\n## 输入方式\n- 被动通读未切分卡片\n- 缺少跨文档对照\n\n## 复习策略\n- 临时抱佛脚集中复习\n- 未使用间隔重复曲线\n",
    },
    LiveCodeTemplate {
        id: "org-roadmap",
        name: "组织架构与里程碑",
        format: LiveCodeFormat::Markdown,
        code: "---\nskeleton: organization\ntheme: business\n---\n\n# 2026 研究计划\n\n## 文献精读\n- 核心论文拆解\n- 关键公式推导\n\n## 实验复现\n- 基准数据集整理\n- 消融实验记录\n\n## 论文撰写\n- 初稿大纲\n- 图表与审稿回复\n",
    },
];

/// Serializes a `Sheet` to Markdown outline or Mermaid `mindmap` live code.
pub fn serialize_live_code(sheet: &Sheet, format: LiveCodeFormat) -> String {
    match format {
        LiveCodeFormat::Markdown => serialize_markdown(sheet),
        LiveCodeFormat::Mermaid => serialize_mermaid(sheet),
    }
}

fn metadata_lines(sheet: &Sheet) -> Vec<String> {
    let mut lines = Vec::new();
    let title = sheet.title.trim();
    if !title.is_empty() && title != sheet.root.title.trim() { lines.push(format!("title: {title}")); }
    if !sheet.theme.is_empty() && !sheet.theme.eq_ignore_ascii_case("aurora") {
        lines.push(format!("theme: {}",sheet.theme));
    }
    if sheet.skeleton != Skeleton::Mindmap { lines.push(format!("skeleton: {}",sheet.skeleton.as_key())); }
    if !sheet.options.rainbow { lines.push("rainbow: false".into()); }
    if !sheet.tapered_default { lines.push("tapered: false".into()); }
    if sheet.options.compact { lines.push("compact: true".into()); }
    if sheet.options.numbering {
        let style = match sheet.numbering_style.as_deref() {
            Some("A.a") => "alpha", Some("I.i") => "roman", None | Some("1.1") => "decimal", Some(s) => s,
        };
        lines.push(format!("numbering: {style}"));
    }
    lines
}

fn serialize_markdown(sheet: &Sheet) -> String {
    let mut counts = HashMap::new();
    count_titles(&sheet.root, &mut counts);
    let mut out = String::new();
    let metadata = metadata_lines(sheet);
    if !metadata.is_empty() {
        out.push_str("---\n");
        for line in metadata { out.push_str(&line); out.push('\n'); }
        out.push_str("---\n");
    }
    out.push_str(&format!("# {}\n", format_md_title(&sheet.root,&counts)));
    write_md_meta_blocks(&mut out, &sheet.root, "");

    for child in &sheet.root.children {
        out.push('\n');
        out.push_str(&format!("## {}\n", format_md_title(child,&counts)));
        write_md_meta_blocks(&mut out, child, "");
        for sub in &child.children {
            write_md_list(&mut out, sub, 0, &counts);
        }
    }
    out
}

fn format_md_title(topic: &Topic, counts:&HashMap<String,usize>) -> String {
    let mut s = String::new();
    if let Some(ref task) = topic.task {
        if task.progress >= 100 {
            s.push_str("[x] ");
        } else {
            s.push_str("[ ] ");
        }
    }
    let title = &topic.title;
    if title.starts_with(['"', '[']) || title.ends_with(')') || title.contains(['\n', '\r']) || title.contains(" @labels") || title.contains(" @task") || title.ends_with(']') || title.contains(" <!-- aexus-id:") {
        s.push_str(&json_string(title));
    } else {
        s.push_str(title);
    }
    if topic.labels.iter().any(|label| label.contains([',', '，', '(', ')', '"', '\n']) || label.trim() != label) {
        s.push_str(&format!(" @labels{}", serde_json::json!(topic.labels)));
    } else if !topic.labels.is_empty() {
        s.push_str(&format!(" ({})", topic.labels.join(", ")));
    }
    if let Some(task) = &topic.task {
        if task.start.is_some() || task.due.is_some() || !task.assignee.is_empty() || (1..100).contains(&task.progress) {
            let mut detail = vec![format!("{}%",task.progress)];
            if let Some(due) = &task.due { detail.push(format!("due: {due}")); }
            if let Some(start) = &task.start { detail.push(format!("start: {start}")); }
            if !task.assignee.is_empty() { detail.push(format!("@{}",task.assignee)); }
            if detail.iter().any(|v| v.contains([',',']','\n'])) {
                s.push_str(&format!(" @task{}",serde_json::json!(task)));
            } else { s.push_str(&format!(" [{}]",detail.join(", "))); }
        }
    }
    // A duplicate label has no unique textual identity after a reparent. Carry its
    // existing ID in a Markdown comment; ordinary unambiguous outlines stay uncluttered.
    if counts.get(title).copied().unwrap_or(0) > 1 {
        s.push_str(&format!(" <!-- aexus-id:{} -->",serde_json::to_string(&topic.id).unwrap_or_default()));
    }
    s
}

fn json_string(s: &str) -> String {
    serde_json::Value::String(s.to_owned()).to_string()
}

fn unquote(s: &str) -> String {
    serde_json::from_str::<String>(s).unwrap_or_else(|_| s.to_owned())
}

fn write_md_meta_blocks(out: &mut String, topic: &Topic, indent: &str) {
    if !topic.notes.is_empty() {
        for line in topic.notes.split('\n') {
            if line.trim_start().starts_with("**Callout:**") || line.strip_prefix('\\').is_some_and(|s| serde_json::from_str::<String>(s).is_ok())
                || line.starts_with(' ') || line.ends_with(' ') {
                out.push_str(&format!("{indent}> \\{}\n", json_string(line)));
            } else {
                out.push_str(&format!("{indent}> {line}\n"));
            }
        }
    }
    if let Some(callout) = &topic.callout {
        out.push_str(&format!("{indent}> **Callout:** {}\n", json_string(callout)));
    }
    if let Some(eq) = topic.equation.as_deref().map(str::trim).filter(|eq| !eq.is_empty()) {
        let delimiter = if eq.starts_with("$$") { "$$" } else { "$" };
        let body = eq.strip_prefix(delimiter)
            .and_then(|body| body.strip_suffix(delimiter))
            .map(str::trim)
            .unwrap_or(eq);
        if !body.is_empty() {
            out.push_str(&format!("{indent}$$\n{indent}{body}\n{indent}$$\n"));
        }
    }
}

fn write_md_list(out: &mut String, topic: &Topic, level: usize, counts:&HashMap<String,usize>) {
    let indent = "  ".repeat(level);
    out.push_str(&format!("{indent}- {}\n", format_md_title(topic,counts)));
    write_md_meta_blocks(out, topic, &format!("{indent}  "));
    for child in &topic.children {
        write_md_list(out, child, level + 1,counts);
    }
}

fn serialize_mermaid(sheet: &Sheet) -> String {
    let mut counts = HashMap::new();
    count_titles(&sheet.root,&mut counts);
    let mut out = String::new();
    for line in metadata_lines(sheet) { out.push_str(&format!("%% {line}\n")); }
    out.push_str("mindmap\n");
    out.push_str(&format!("  root{}\n", mermaid_shape(&sheet.root)));
    for child in &sheet.root.children {
        write_mermaid_node(&mut out, child, 2,&counts);
    }
    out
}

fn write_mermaid_node(out: &mut String, topic: &Topic, depth: usize, counts:&HashMap<String,usize>) {
    let indent = "  ".repeat(depth);
    if counts.get(&topic.title).copied().unwrap_or(0) > 1 {
        out.push_str(&format!("{indent}%% aexus-id: {}\n",json_string(&topic.id)));
    }
    out.push_str(&format!("{indent}{}\n", mermaid_shape(topic)));
    for child in &topic.children {
        write_mermaid_node(out, child, depth + 1,counts);
    }
}

fn mermaid_shape(topic: &Topic) -> String {
    let title = &topic.title;
    let safe = if title.contains(['(', ')', '[', ']', '{', '}', '"', '\\', '\n'])
        || title.starts_with("%%") { json_string(title) } else { title.to_owned() };
    match topic.style.shape.as_str() {
        "ellipse" | "circle" => format!("(({safe}))"),
        "cloud" => format!(")){safe}(("),
        "hexagon" => format!("{{{{{safe}}}}}"),
        "rectangle" => format!("[{safe}]"),
        _ => format!("({safe})"),
    }
}

// The opening YAML block configures every sheet. Horizontal rules in notes, fenced
// code, and display math remain content; only a standalone rule in the body splits sheets.
fn markdown_sheet_inputs(code: &str) -> Vec<String> {
    let lines: Vec<_> = code.trim_start_matches('\u{feff}').lines().collect();
    let first = lines.iter().position(|line| !line.trim().is_empty()).unwrap_or(lines.len());
    let mut body = first;
    let mut frontmatter = String::new();
    if lines.get(first).is_some_and(|line| line.trim() == "---") {
        for (i, line) in lines.iter().enumerate().skip(first + 1) {
            let line = line.trim();
            if line == "---" {
                frontmatter = lines[first..=i].join("\n");
                frontmatter.push('\n');
                body = i + 1;
                break;
            }
            if !line.is_empty() && !line.contains(':') { break; }
        }
    }
    let mut sections = Vec::new();
    let mut start = body;
    let mut fence: Option<(char,usize)> = None;
    let mut math = false;
    for (i, raw) in lines.iter().enumerate().skip(body) {
        let line = raw.trim();
        if let Some((marker,n)) = fence {
            if line.len() >= n && line.chars().all(|c| c == marker) { fence = None; }
            continue;
        }
        if line == "$$" { math = !math; continue; }
        if math { continue; }
        if line.starts_with("```") || line.starts_with("~~~") {
            let marker = line.chars().next().unwrap();
            fence = Some((marker,line.chars().take_while(|c| *c == marker).count()));
            continue;
        }
        if matches!(line, "---" | "***") {
            if lines[start..i].iter().any(|l| !l.trim().is_empty()) {
                sections.push(format!("{}{}", frontmatter, lines[start..i].join("\n")));
            }
            start = i + 1;
        }
    }
    if lines[start..].iter().any(|l| !l.trim().is_empty()) {
        sections.push(format!("{}{}", frontmatter, lines[start..].join("\n")));
    }
    sections
}

/// Import the complete Markdown document, preserving every sheet in document order.
pub fn parse_markdown_workbook(input: &str) -> anyhow::Result<Workbook> {
    let mut sheets = Vec::new();
    for section in markdown_sheet_inputs(input) {
        let mut parsed = parse_markdown(&section, None);
        if !sheets.is_empty() { parsed.sheet.title.clone_from(&parsed.sheet.root.title); }
        sheets.push(parsed.sheet);
    }
    anyhow::ensure!(!sheets.is_empty(), "Markdown 没有可导入的画布");
    Ok(Workbook::new(sheets))
}

/// Parses Markdown or Mermaid live code into an updated `Sheet`, reconciling existing topic IDs
/// and styles from `base` so canvas metadata, excerpt links, boundaries, and relationships survive live edits.
pub fn parse_live_code(
    code: &str,
    format: LiveCodeFormat,
    base: Option<&Sheet>,
) -> LiveCodeResult {
    let mut result = match format {
        LiveCodeFormat::Markdown => {
            let sections = markdown_sheet_inputs(code);
            if sections.len() > 1 {
                let sheet = base.cloned().unwrap_or_else(|| parse_markdown(&sections[0], None).sheet);
                return LiveCodeResult { sheet, format, warnings: vec![format!(
                    "检测到 {} 张画布。当前编辑器每次编辑一张画布，请使用 Markdown 工作簿导入以保留全部画布。", sections.len())] };
            }
            parse_markdown(sections.first().map_or(code, String::as_str), base)
        },
        LiveCodeFormat::Mermaid => parse_mermaid(code, base),
    };
    if let Some(previous) = base {
        let mut by_title = HashMap::new();
        let mut title_counts = HashMap::new();
        index_titles(&previous.root, &mut by_title);
        count_titles(&result.sheet.root, &mut title_counts);
        let mut new_ids = HashSet::new();
        result.sheet.root.collect_ids(&mut new_ids);
        let explicit: HashMap<&str,&Topic> = by_title.values().flatten().copied()
            .filter(|t| new_ids.contains(&t.id)).map(|t| (t.id.as_str(),t)).collect();
        let mut used = HashSet::new();
        reconcile(&mut result.sheet.root, Some(&previous.root), format,
                  &by_title, &title_counts, &explicit, &mut used);
        let sheet = &mut result.sheet;
        let mut ids = HashSet::new();
        sheet.root.collect_ids(&mut ids);
        for topic in &sheet.floating { topic.collect_ids(&mut ids); }
        sheet.relationships.retain(|r| ids.contains(&r.source) && ids.contains(&r.target));
        for b in &mut sheet.boundaries { b.topics.retain(|id| ids.contains(id)); }
        sheet.boundaries.retain(|b| !b.topics.is_empty() || b.fixed_rect().is_some());
        for s in &mut sheet.summaries { s.topics.retain(|id| ids.contains(id)); }
        sheet.summaries.retain(|s| !s.topics.is_empty());
    }
    result
}

fn index_titles<'a>(topic: &'a Topic, index: &mut HashMap<&'a str, Vec<&'a Topic>>) {
    index.entry(topic.title.as_str()).or_default().push(topic);
    for t in &topic.children { index_titles(t, index); }
}

fn count_titles(topic: &Topic, counts: &mut HashMap<String, usize>) {
    *counts.entry(topic.title.clone()).or_default() += 1;
    for t in &topic.children { count_titles(t, counts); }
}

fn reconcile<'a>(
    new: &mut Topic, old: Option<&'a Topic>, format: LiveCodeFormat,
    index: &HashMap<&'a str, Vec<&'a Topic>>, counts: &HashMap<String, usize>,
    explicit: &HashMap<&'a str,&'a Topic>, used: &mut HashSet<&'a str>,
) {
    if let Some(previous) = old {
        used.insert(previous.id.as_str());
        let shape = new.style.shape.clone();
        new.style = previous.style.clone();
        new.id.clone_from(&previous.id);
        new.extras.clone_from(&previous.extras);
        new.native_fields.clone_from(&previous.native_fields);
        new.foreign_id.clone_from(&previous.foreign_id);
        new.collapsed = previous.collapsed;
        new.position = previous.position.clone();
        new.skeleton = previous.skeleton;
        new.sticker.clone_from(&previous.sticker);
        new.callout_offset = previous.callout_offset.clone();
        new.markers.clone_from(&previous.markers);
        new.link.clone_from(&previous.link);
        if format == LiveCodeFormat::Mermaid {
            // Mermaid edits the shape and title. Everything outside its grammar is canvas state.
            // Some inspector shapes share Mermaid's rounded fallback. Keep the richer
            // original shape when its textual projection did not change.
            if parse_mermaid_node_text(&mermaid_shape(previous)).1 != shape { new.style.shape = shape; }
            new.labels.clone_from(&previous.labels);
            new.equation.clone_from(&previous.equation);
            new.notes.clone_from(&previous.notes);
            new.task.clone_from(&previous.task);
            new.callout.clone_from(&previous.callout);
        } else if let Some(prior) = &previous.task {
            if let Some(task) = &mut new.task {
                // A bare checkbox updates completion while retaining task fields it cannot represent.
                if task.start.is_none() && task.due.is_none() && task.assignee.is_empty() {
                    task.start.clone_from(&prior.start);
                    task.due.clone_from(&prior.due);
                    task.assignee.clone_from(&prior.assignee);
                }
            } else {
                new.task = Some(prior.clone());
            }
        }
    }
    let siblings = old.map_or(&[][..], |o| o.children.as_slice());
    let mut matches = vec![None; new.children.len()];

    // An explicit identity may have moved to any branch, even under a new title.
    for (slot, child) in matches.iter_mut().zip(&new.children) {
        if let Some(&original) = explicit.get(child.id.as_str()) {
            if used.insert(original.id.as_str()) { *slot = Some(original); }
        }
    }
    // Reserve all exact matches before assigning an old position to a renamed sibling.
    for (slot, child) in matches.iter_mut().zip(&new.children) {
        if slot.is_some() { continue; }
        let available = |t: &Topic| !used.contains(t.id.as_str()) && !explicit.contains_key(t.id.as_str());
        let same_title = siblings.iter().filter(|t| t.title == child.title && available(t));
        let candidate = same_title.clone().find(|t| t.children.iter().map(|v| &v.title)
            .eq(child.children.iter().map(|v| &v.title)))
            .or_else(|| same_title.into_iter().next())
            .or_else(|| {
                let group = index.get(child.title.as_str())?;
                (group.len() == 1 && counts.get(&child.title) == Some(&1)
                    && available(group[0])).then_some(group[0])
            });
        if let Some(original) = candidate {
            used.insert(original.id.as_str());
            *slot = Some(original);
        }
    }
    for (position, slot) in matches.iter_mut().enumerate() {
        if slot.is_some() { continue; }
        if let Some(original) = siblings.get(position) {
            let named_elsewhere = counts.get(&original.title) == Some(&1)
                && index.get(original.title.as_str()).is_some_and(|group| group.len() == 1);
            if !named_elsewhere && !explicit.contains_key(original.id.as_str()) && used.insert(original.id.as_str()) {
                *slot = Some(original);
            }
        }
    }
    for (child, candidate) in new.children.iter_mut().zip(matches) {
        if candidate.is_none() && explicit.contains_key(child.id.as_str()) {
            child.id = uuid::Uuid::new_v4().to_string();
        }
        reconcile(child, candidate, format, index, counts, explicit, used);
    }
}

fn apply_directive(sheet: &mut Sheet, key: &str, value: &str, warnings: &mut Vec<String>) {
    let value = value.trim();
    match key.trim().to_ascii_lowercase().as_str() {
        "title" => sheet.title = value.to_owned(),
        "skeleton" | "structure" => {
            if let Some(s) = Skeleton::from_str_loose(value) { sheet.skeleton = s; }
            else { warnings.push(format!("未识别骨架 {value}")); }
        }
        "theme" => sheet.theme = value.to_owned(),
        "compact" | "rainbow" | "tapered" => {
            let value = match value.to_ascii_lowercase().as_str() {
                "true" | "yes" | "on" => true,
                "false" | "no" | "off" => false,
                _ => { warnings.push(format!("{key} 需要布尔值")); return; }
            };
            match key.trim().to_ascii_lowercase().as_str() {
                "compact" => sheet.options.compact = value,
                "rainbow" => sheet.options.rainbow = value,
                _ => sheet.tapered_default = value,
            }
        }
        "numbering" => {
            sheet.options.numbering = !matches!(value,"none"|"false"|"off");
            sheet.numbering_style = sheet.options.numbering.then(|| match value {
                "alpha" => "A.a", "roman" => "I.i", "true" | "decimal" => "1.1", s => s
            }.to_owned());
        }
        _ => {}
    }
}

fn parse_markdown(code: &str, base: Option<&Sheet>) -> LiveCodeResult {
    let mut warnings = Vec::new();
    let mut sheet = base
        .cloned()
        .unwrap_or_else(|| Sheet::new("", Topic::new("中心主题")));
    sheet.root = Topic::new("中心主题");

    let lines: Vec<&str> = code.lines().collect();
    let mut idx = 0usize;

    // Optional YAML frontmatter
    if lines.first().is_some_and(|l| l.trim() == "---") {
        idx = 1;
        while idx < lines.len() && lines[idx].trim() != "---" {
            let line = lines[idx].trim();
            if let Some((k, v)) = line.split_once(':') {
                apply_directive(&mut sheet, k, v, &mut warnings);
            }
            idx += 1;
        }
        if idx < lines.len() {
            idx += 1;
        }
    }

    let label_re = Regex::new(r"^(.*?)\s*\(([^()]+)\)\s*$").unwrap();
    let mut fence: Option<String> = None;
    let mut math_lines: Option<Vec<String>> = None;
    let mut heading_rank = 0usize;
    let mut root_set = false;
    // Stack of (depth_rank, path_indices_from_root)
    let mut stack: Vec<(usize, Vec<usize>)> = Vec::new();
    let mut last_path: Option<Vec<usize>> = None;
    let mut written_notes = HashSet::new();

    fn append_note(target:&mut Topic, written:&mut HashSet<String>, line:&str) {
        if !written.insert(target.id.clone()) { target.notes.push('\n'); }
        target.notes.push_str(line);
    }
    while idx < lines.len() {
        let raw = lines[idx];
        let trimmed = raw.trim();
        idx += 1;
        if let Some(target) = last_path.as_deref().and_then(|p| topic_at_path_mut(&mut sheet.root,p)) {
            if fence.is_some() || trimmed.starts_with("~~~") || trimmed.starts_with("```") {
                append_note(target,&mut written_notes,raw.trim_start());
                if let Some(delimiter) = &fence {
                    if trimmed == delimiter { fence = None; }
                } else {
                    let mark = trimmed.chars().next().unwrap();
                    fence = Some(trimmed.chars().take_while(|c| *c == mark).collect());
                }
                continue;
            }
            if trimmed == "$$" {
                if let Some(lines) = math_lines.take() {
                    let body = lines.join("\n");
                    if !body.trim().is_empty() { target.equation = Some(body.trim().to_owned()); }
                }
                else { math_lines = Some(Vec::new()); }
                continue;
            }
            if let Some(lines) = &mut math_lines { lines.push(raw.to_owned()); continue; }
            if let Some(body) = trimmed.strip_prefix("$$").and_then(|s| s.strip_suffix("$$")) {
                target.equation = Some(body.trim().to_owned());
                continue;
            }
        }
        if trimmed.is_empty() { continue; }
        if let Some(quote) = trimmed.strip_prefix('>') {
            let q = quote.trim_start();
            if let Some(ref path) = last_path {
                if let Some(target) = topic_at_path_mut(&mut sheet.root, path) {
                    if let Some(literal) = q.strip_prefix('\\').and_then(|s| serde_json::from_str::<String>(s).ok()) {
                        append_note(target,&mut written_notes,&literal);
                    } else if let Some(callout) = q.strip_prefix("**Callout:**") {
                        target.callout = Some(unquote(callout.trim_start()));
                    } else {
                        append_note(target,&mut written_notes,q);
                    }
                }
            } else {
                if !sheet.root.notes.is_empty() {
                    sheet.root.notes.push('\n');
                }
                sheet.root.notes.push_str(q);
            }
            continue;
        }

        let marks = trimmed.bytes().take_while(|&c| c == b'#').count();
        let heading = (1..=6).contains(&marks) && trimmed.as_bytes().get(marks) == Some(&b' ');
        let bullet = trimmed.strip_prefix("- ").or_else(|| trimmed.strip_prefix("* "))
            .or_else(|| trimmed.strip_prefix("+ ")).or_else(|| {
                let (number, text) = trimmed.split_once(". ")?;
                (!number.is_empty() && number.bytes().all(|b| b.is_ascii_digit())).then_some(text)
            });
        let (text, rank) = if heading {
            heading_rank = marks * 1024;
            (trimmed[marks..].trim(), heading_rank)
        } else if let Some(item) = bullet {
            let width: usize = raw.chars().take_while(|c| *c == ' ' || *c == '\t')
                .map(|c| if c == '\t' { 4 } else { 1 }).sum();
            (item, heading_rank + 1 + width)
        } else if !root_set && !matches!(trimmed, "-" | "*" | "+" | "#") {
            (trimmed, 0)
        } else {
            if let Some(target) = last_path.as_deref().and_then(|p| topic_at_path_mut(&mut sheet.root, p)) {
                append_note(target,&mut written_notes,trimmed);
            }
            continue;
        };
        let hint = text.strip_suffix(" -->").and_then(|s| s.rsplit_once(" <!-- aexus-id:"))
            .and_then(|(value,id)| serde_json::from_str::<String>(id).ok().map(|id| (value,id)));
        let text = hint.as_ref().map_or(text, |(s,_)| *s);
        let (title, labels, task) = parse_title_meta(text, &label_re);
        let mut topic = Topic::new(title);
        if let Some((_,id)) = hint {
            if base.and_then(|s| s.find(&id)).is_some() { topic.id = id; }
        }
        topic.labels = labels;
        topic.task = task;
        if !root_set {
            sheet.root = topic;
            root_set = true;
            last_path = Some(Vec::new());
            stack.push((rank, Vec::new()));
        } else {
            while stack.len() > 1 && stack.last().is_some_and(|(r, _)| *r >= rank) { stack.pop(); }
            let parent = stack.last().map_or(&[][..], |(_, p)| p.as_slice());
            let path = push_at_path(&mut sheet.root, parent, topic);
            stack.push((rank, path.clone()));
            last_path = Some(path);
        }
    }
    if let Some(lines) = math_lines {
        warnings.push("公式缺少结束分隔符 $$".to_owned());
        if let Some(target) = last_path.as_deref().and_then(|p| topic_at_path_mut(&mut sheet.root,p)) {
            target.equation = Some(lines.join("\n"));
        }
    }
    if !root_set {
        warnings.push("尚未输入主题".to_owned());
        if let Some(original) = base { sheet = original.clone(); }
    }

    if base.is_none() && sheet.title.is_empty() { sheet.title.clone_from(&sheet.root.title); }
    LiveCodeResult {
        sheet,
        format: LiveCodeFormat::Markdown,
        warnings,
    }
}

fn parse_title_meta(raw: &str, label_re: &Regex) -> (String, Vec<String>, Option<TaskInfo>) {
    let mut s = raw.trim();
    let mut task = None;
    if let Some(rest) = s.strip_prefix("[x] ").or_else(|| s.strip_prefix("[X] ")) {
        task = Some(TaskInfo {
            progress: 100,
            ..Default::default()
        });
        s = rest.trim();
    } else if let Some(rest) = s.strip_prefix("[ ] ") {
        task = Some(TaskInfo {
            progress: 0,
            ..Default::default()
        });
        s = rest.trim();
    }

    if let Some((title, meta)) = s.rsplit_once(" @task") {
        if let Ok(parsed) = serde_json::from_str::<TaskInfo>(meta) {
            task = Some(parsed);
            s = title.trim_end();
        }
    } else if let Some((title, block)) = s.strip_suffix(']').and_then(|v| v.rsplit_once(" [")) {
        let mut fields = block.split(',').map(str::trim);
        if let Some(progress) = fields.next().and_then(|v| v.strip_suffix('%')?.parse::<i32>().ok()) {
            let info = task.get_or_insert_with(TaskInfo::default);
            info.progress = progress.clamp(0,100);
            for field in fields {
                if let Some(due) = field.strip_prefix("due:") { info.due = Some(due.trim().into()); }
                else if let Some(start) = field.strip_prefix("start:") { info.start = Some(start.trim().into()); }
                else if let Some(owner) = field.strip_prefix('@') { info.assignee = owner.to_owned(); }
            }
            s = title.trim_end();
        }
    }
    if let Some((title, labels)) = s.rsplit_once(" @labels") {
        if let Ok(labels) = serde_json::from_str::<Vec<String>>(labels) {
            return (unquote(title.trim_end()), labels, task);
        }
    }
    if let Some(caps) = label_re.captures(s) {
        let title = caps.get(1).map(|m| m.as_str().trim()).unwrap_or(s);
        let tags_raw = caps.get(2).map(|m| m.as_str()).unwrap_or("");
        let labels: Vec<String> = tags_raw
            .split([',', '，'])
            .map(|x| x.trim().to_string())
            .filter(|x| !x.is_empty())
            .collect();
        if !title.is_empty() && !labels.is_empty() {
            return (unquote(title), labels, task);
        }
    }
    (unquote(s), Vec::new(), task)
}

fn parse_mermaid(code: &str, base: Option<&Sheet>) -> LiveCodeResult {
    let mut warnings = Vec::new();
    let mut sheet = base
        .cloned()
        .unwrap_or_else(|| Sheet::new("", Topic::new("中心主题")));
    sheet.root = Topic::new("中心主题");

    let mut in_mindmap = false;
    let mut next_id: Option<String> = None;
    let mut root_indent: Option<usize> = None;
    let mut stack: Vec<(usize, Vec<usize>)> = Vec::new();

    for raw in code.lines() {
        let trimmed = raw.trim();
        if trimmed.is_empty() || trimmed.starts_with("```") {
            continue;
        }
        if let Some(comment) = trimmed.strip_prefix("%%") {
            if let Some((k, v)) = comment.split_once(':') {
                if k.trim() == "aexus-id" { next_id = serde_json::from_str(v.trim()).ok(); }
                else { apply_directive(&mut sheet, k, v, &mut warnings); }
            }
            continue;
        }
        if trimmed == "mindmap" {
            in_mindmap = true;
            continue;
        }
        if !in_mindmap {
            continue;
        }

        let indent = raw.len() - raw.trim_start_matches([' ', '\t']).len();
        let (title, shape) = parse_mermaid_node_text(trimmed);
        if root_indent.is_none() {
            root_indent = Some(indent);
            sheet.root.title = title;
            sheet.root.style.shape = shape;
            stack.push((indent, Vec::new()));
            continue;
        }

        while stack.len() > 1 && stack.last().is_some_and(|(ind, _)| *ind >= indent) {
            stack.pop();
        }
        let parent_path = stack.last().map(|(_, p)| p.clone()).unwrap_or_default();
        let mut t = Topic::new(title);
        if let Some(id) = next_id.take() {
            if base.and_then(|s| s.find(&id)).is_some() { t.id = id; }
        }
        t.style.shape = shape;
        let path = push_at_path(&mut sheet.root, &parent_path, t);
        stack.push((indent, path));
    }

    if root_indent.is_none() {
        if let Some(previous) = base { sheet = previous.clone(); }
        warnings.push("未检测到 `mindmap` 头部声明".to_string());
    }

    if base.is_none() && sheet.title.is_empty() { sheet.title.clone_from(&sheet.root.title); }
    LiveCodeResult {
        sheet,
        format: LiveCodeFormat::Mermaid,
        warnings,
    }
}

fn parse_mermaid_node_text(raw: &str) -> (String, String) {
    let first = raw.find(['(', '[', '{', ')']);
    let s = first.filter(|&at| raw[..at].chars().all(|c| c.is_ascii_alphanumeric() || matches!(c, '_' | '-')))
        .map_or(raw, |at| &raw[at..]);
    for (left, right, shape) in [
        ("((", "))", "ellipse"), ("{{", "}}", "hexagon"), ("))", "((", "cloud"),
        (")", "(", "cloud"), ("[", "]", "rectangle"), ("(", ")", "rounded"),
    ] {
        if let Some(inner) = s.strip_prefix(left).and_then(|t| t.strip_suffix(right)) {
            return (unquote(inner.trim()), shape.to_owned());
        }
    }
    (unquote(raw), "rounded".to_owned())
}

fn topic_at_path_mut<'a>(root: &'a mut Topic, path: &[usize]) -> Option<&'a mut Topic> {
    let mut cur = root;
    for &idx in path {
        cur = cur.children.get_mut(idx)?;
    }
    Some(cur)
}

fn push_at_path(root: &mut Topic, parent_path: &[usize], child: Topic) -> Vec<usize> {
    if let Some(parent) = topic_at_path_mut(root, parent_path) {
        let idx = parent.children.len();
        parent.children.push(child);
        let mut p = parent_path.to_vec();
        p.push(idx);
        p
    } else {
        let idx = root.children.len();
        root.children.push(child);
        vec![idx]
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn preserves_identity_when_reordering_renaming_and_moving() {
        let mut sheet = parse_live_code("# Book\n## A\n- Same\n- Move\n## B\n- Same\n- Rename\n",
                                         LiveCodeFormat::Markdown,None).sheet;
        let first = sheet.root.children[0].children[0].id.clone();
        let moved = sheet.root.children[0].children[1].id.clone();
        let second = sheet.root.children[1].children[0].id.clone();
        let renamed = sheet.root.children[1].children[1].id.clone();
        sheet.find_mut(&moved).unwrap().set_source_metadata(Some("ex"), Some("doc"), Some(5), None);
        sheet.relationships.push(crate::model::Relationship::new(&moved,&first,"ref"));
        let reordered = parse_live_code("# Book\n## B\n- Same\n- Renamed\n## A\n- Same\n- Move",
                                        LiveCodeFormat::Markdown,Some(&sheet)).sheet;
        assert_eq!(reordered.root.children[0].children[0].id,second);
        assert_eq!(reordered.root.children[0].children[1].id,renamed);
        let edited = parse_live_code("# Book\n## B\n- Same\n- Renamed\n- Move\n## A\n- Same",
                                     LiveCodeFormat::Markdown,Some(&reordered)).sheet;
        assert_eq!(edited.root.children[0].children[2].id,moved);
        assert_eq!(edited.find(&moved).unwrap().excerpt_id(),Some("ex"));
        assert_eq!(edited.relationships.len(),1);
        let deleted = parse_live_code("# Book\n## B\n- Same\n- Renamed\n- Move",
                                      LiveCodeFormat::Markdown,Some(&edited)).sheet;
        assert!(deleted.relationships.is_empty());
        assert!(deleted.find(&first).is_none());
    }

    #[test]
    fn rename_and_insert_in_one_paste_preserve_sources_styles_and_edges() {
        for (format, edited) in [
            (LiveCodeFormat::Markdown,"# Root\n- X\n- B\n- C"),
            (LiveCodeFormat::Mermaid,"mindmap\n  root((Root))\n    X\n    B\n    C"),
        ] {
            let mut sheet = parse_markdown("# Root\n- A\n- B", None).sheet;
            let old = sheet.root.children[0].id.clone();
            let other = sheet.root.children[1].id.clone();
            sheet.root.children[0].set_source_metadata(Some("ex"),Some("doc"),Some(0),None);
            sheet.root.children[0].style.fill = Some("#345678".into());
            sheet.relationships.push(crate::model::Relationship::new(&old,&other,"ref"));
            let updated = parse_live_code(edited, format, Some(&sheet)).sheet;
            assert_eq!(updated.root.children.len(),3);
            assert_eq!(updated.root.children[0].id,old);
            assert_eq!(updated.root.children[1].id,other);
            assert_eq!(updated.root.children[0].excerpt_id(),Some("ex"));
            assert_eq!(updated.root.children[0].style.fill.as_deref(),Some("#345678"));
            assert_eq!(updated.relationships,sheet.relationships);
        }
    }

    #[test]
    fn imports_markdown_sheets_without_interpreting_literal_rules() {
        for marker in ["---","***"] {
            let code = format!("---\ntitle: Index\ntheme: classic\n---\n# Alpha\n~~~\n---\n~~~\n$$\n***\n$$\n{marker}\n# Beta\n- B");
            let book = parse_markdown_workbook(&code).unwrap();
            assert_eq!(book.sheets.len(),2);
            assert_eq!(book.sheets[0].title,"Index");
            assert_eq!(book.sheets[0].root.title,"Alpha");
            assert_eq!(book.sheets[0].root.notes,"~~~\n---\n~~~");
            assert_eq!(book.sheets[0].root.equation.as_deref(),Some("***"));
            assert_eq!(book.sheets[1].title,"Beta");
            assert_eq!(book.sheets[1].root.children[0].title,"B");
            assert_eq!(book.sheets[1].theme,"classic");
            let original = Sheet::new("Current",Topic::new("Keep"));
            let result = parse_live_code(&code,LiveCodeFormat::Markdown,Some(&original));
            assert_eq!(result.sheet,original);
            assert!(!result.warnings.is_empty());
        }
    }

    #[test]
    fn native_theme_directives_inherit_defaults_without_shifting_the_outline() {
        let mut sheet = Sheet::new("Reading",Topic::new("Reading"));
        sheet.theme = "Aurora".into();
        sheet.skeleton = Skeleton::Tree;
        assert_eq!(serialize_live_code(&sheet,LiveCodeFormat::Markdown),"---\nskeleton: tree\n---\n# Reading\n");
        for fmt in [LiveCodeFormat::Markdown,LiveCodeFormat::Mermaid] {
            let implicit = serialize_live_code(&sheet,fmt);
            assert!(!implicit.contains("theme:"));
            assert_eq!(parse_live_code(&implicit,fmt,None).sheet.theme,"aurora");
            let mut other = sheet.clone();
            other.theme = "classic".into();
            assert_eq!(parse_live_code(&implicit,fmt,Some(&other)).sheet.theme,"classic");
            let explicit = serialize_live_code(&other,fmt);
            assert!(explicit.contains("theme: classic"));
            assert_eq!(parse_live_code(&explicit,fmt,Some(&sheet)).sheet.theme,"classic");
        }
    }

    #[test]
    fn duplicate_identity_hints_move_with_their_subtree() {
        let sheet = parse_live_code("# Root\n## A\n- Twin\n## B\n- Twin",LiveCodeFormat::Markdown,None).sheet;
        let code = serialize_live_code(&sheet,LiveCodeFormat::Markdown);
        let twins: Vec<_> = code.lines().filter(|l| l.starts_with("- Twin")).collect();
        assert_eq!(twins.len(),2);
        let moved = format!("# Root\n## A\n## B\n{}\n{}",twins[1],twins[0]);
        let result = parse_live_code(&moved,LiveCodeFormat::Markdown,Some(&sheet)).sheet;
        assert_eq!(result.root.children[1].children[1].id,sheet.root.children[0].children[0].id);
        assert_eq!(result.root.children[1].children[0].id,sheet.root.children[1].children[0].id);
    }

    #[test]
    fn markdown_keeps_formula_notes_separate_from_equations() {
        let note = r"$R(t) = \frac{a}{b}$";
        let legacy = format!("# Root\n> \\{}\n", json_string(note));
        let parsed = parse_live_code(&legacy, LiveCodeFormat::Markdown, None);
        assert_eq!(parsed.sheet.root.notes, note);
        assert!(parsed.sheet.root.equation.is_none());

        for equation in [r"z = \sqrt{x}", "a + b\n= c"] {
            let mut sheet = parsed.sheet.clone();
            sheet.root.equation = Some(format!("${equation}$"));
            sheet.root.callout = Some("重点".to_owned());
            let code = serialize_live_code(&sheet, LiveCodeFormat::Markdown);
            assert!(code.contains(&format!("> {note}\n")));
            assert!(code.contains(&format!("$$\n{equation}\n$$\n")));
            let copy = parse_live_code(&code, LiveCodeFormat::Markdown, None);
            assert_eq!(copy.sheet.root.notes, note);
            assert_eq!(copy.sheet.root.equation.as_deref(), Some(equation));
            assert_eq!(copy.sheet.root.callout.as_deref(), Some("重点"));
        }
    }

    #[test]
    fn roundtrips_markdown_and_mermaid() {
        let md = LIVE_CODE_TEMPLATES[0].code;
        let parsed = parse_live_code(md, LiveCodeFormat::Markdown, None);
        assert_eq!(parsed.sheet.skeleton, Skeleton::Tree);
        assert_eq!(parsed.sheet.root.title, "主动精读与认知重构");
        assert_eq!(parsed.sheet.root.children.len(), 1);
        assert_eq!(parsed.sheet.root.children[0].children.len(), 3);
        let re_md = serialize_live_code(&parsed.sheet, LiveCodeFormat::Markdown);
        assert!(re_md.contains("skeleton: tree"));
        assert!(re_md.contains("哈佛实验, 重点"));

        let mmd = serialize_live_code(&parsed.sheet, LiveCodeFormat::Mermaid);
        let parsed_mmd = parse_live_code(&mmd, LiveCodeFormat::Mermaid, Some(&parsed.sheet));
        assert_eq!(parsed_mmd.sheet.root.title, "主动精读与认知重构");
    }
}
