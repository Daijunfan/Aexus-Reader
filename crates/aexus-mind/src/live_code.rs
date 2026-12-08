use crate::model::{Sheet, Skeleton, TaskInfo, Topic};
use regex::Regex;
use serde::{Deserialize, Serialize};
use std::collections::HashMap;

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
        code: "%% skeleton: mindmap\n%% theme: aurora\nmindmap\n  root((Aexus Reader v4))\n    Rust 核心引擎\n      SQLite WAL + FTS5\n      PDFium 离屏瓦片\n      FSRS v5 调度器\n    多骨架脑图\n      23 种结构骨架\n      Canvas 2D 高帧率渲染\n      Live Code 双向同步\n    跨平台体验\n      macOS Apple Silicon\n      Windows x64 原生\n",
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

fn serialize_markdown(sheet: &Sheet) -> String {
    let mut out = String::new();
    out.push_str("---\n");
    out.push_str(&format!("skeleton: {}\n", sheet.skeleton.as_key()));
    if sheet.theme != "classic" && !sheet.theme.is_empty() {
        out.push_str(&format!("theme: {}\n", sheet.theme));
    }
    if !sheet.options.rainbow {
        out.push_str("rainbow: false\n");
    }
    out.push_str("---\n\n");
    out.push_str(&format!("# {}\n", format_md_title(&sheet.root)));
    write_md_meta_blocks(&mut out, &sheet.root, "");

    for child in &sheet.root.children {
        out.push('\n');
        out.push_str(&format!("## {}\n", format_md_title(child)));
        write_md_meta_blocks(&mut out, child, "");
        for sub in &child.children {
            write_md_list(&mut out, sub, 0);
        }
    }
    out
}

fn format_md_title(topic: &Topic) -> String {
    let mut s = String::new();
    if let Some(ref task) = topic.task {
        if task.progress >= 100 {
            s.push_str("[x] ");
        } else {
            s.push_str("[ ] ");
        }
    }
    s.push_str(&topic.title);
    if !topic.labels.is_empty() {
        s.push_str(&format!(" ({})", topic.labels.join(", ")));
    }
    s
}

fn write_md_meta_blocks(out: &mut String, topic: &Topic, indent: &str) {
    if !topic.notes.trim().is_empty() {
        for line in topic.notes.lines() {
            if line.trim().is_empty() {
                out.push_str(&format!("{indent}> \n"));
            } else {
                out.push_str(&format!("{indent}> {line}\n"));
            }
        }
    }
    if let Some(ref eq) = topic.equation {
        if !eq.trim().is_empty() {
            out.push_str(&format!("{indent}> ${eq}$\n"));
        }
    }
}

fn write_md_list(out: &mut String, topic: &Topic, level: usize) {
    let indent = "  ".repeat(level);
    out.push_str(&format!("{indent}- {}\n", format_md_title(topic)));
    write_md_meta_blocks(out, topic, &format!("{indent}  "));
    for child in &topic.children {
        write_md_list(out, child, level + 1);
    }
}

fn serialize_mermaid(sheet: &Sheet) -> String {
    let mut out = String::new();
    out.push_str(&format!("%% skeleton: {}\n", sheet.skeleton.as_key()));
    out.push_str(&format!("%% theme: {}\n", sheet.theme));
    out.push_str("mindmap\n");
    out.push_str(&format!("  root(({}))\n", sanitize_mermaid(&sheet.root.title)));
    for child in &sheet.root.children {
        write_mermaid_node(&mut out, child, 2);
    }
    out
}

fn write_mermaid_node(out: &mut String, topic: &Topic, depth: usize) {
    let indent = "  ".repeat(depth);
    let safe = sanitize_mermaid(&topic.title);
    let wrapped = match topic.style.shape.as_str() {
        "ellipse" => format!("(({safe}))"),
        "cloud" => format!("){safe}("),
        "hexagon" => format!("{{{{{safe}}}}}"),
        "rectangle" => format!("[{safe}]"),
        _ => format!("({safe})"),
    };
    out.push_str(&format!("{indent}{wrapped}\n"));
    for child in &topic.children {
        write_mermaid_node(out, child, depth + 1);
    }
}

fn sanitize_mermaid(s: &str) -> String {
    s.replace('\n', " ").replace(['(', ')', '[', ']', '{', '}'], "")
}

/// Parses Markdown or Mermaid live code into an updated `Sheet`, reconciling existing topic IDs
/// and styles from `base` so canvas metadata, excerpt links, boundaries, and relationships survive live edits.
pub fn parse_live_code(
    code: &str,
    format: LiveCodeFormat,
    base: Option<&Sheet>,
) -> LiveCodeResult {
    let mut result = match format {
        LiveCodeFormat::Markdown => parse_markdown(code, base),
        LiveCodeFormat::Mermaid => parse_mermaid(code, base),
    };
    if let Some(prev) = base {
        let mut prev_by_title: HashMap<String, &Topic> = HashMap::new();
        index_topics(&prev.root, &mut prev_by_title);
        reconcile_topic(&mut result.sheet.root, &prev.root, &prev_by_title);
        result.sheet.id = prev.id.clone();
        result.sheet.title = prev.title.clone();
        result.sheet.floating = prev.floating.clone();
        result.sheet.boundaries = prev.boundaries.clone();
        result.sheet.summaries = prev.summaries.clone();
        result.sheet.relationships = prev.relationships.clone();
    }
    result
}

fn index_topics<'a>(topic: &'a Topic, map: &mut HashMap<String, &'a Topic>) {
    map.entry(topic.title.trim().to_string()).or_insert(topic);
    for c in &topic.children {
        index_topics(c, map);
    }
}

fn reconcile_topic(new_t: &mut Topic, prev_root: &Topic, prev_by_title: &HashMap<String, &Topic>) {
    let matched = prev_by_title
        .get(new_t.title.trim())
        .copied()
        .or_else(|| {
            if new_t.title == prev_root.title {
                Some(prev_root)
            } else {
                None
            }
        });
    if let Some(old) = matched {
        new_t.id = old.id.clone();
        new_t.style = old.style.clone();
        new_t.skeleton = old.skeleton;
        new_t.extras = old.extras.clone();
        new_t.markers = old.markers.clone();
        new_t.link = old.link.clone();
        new_t.collapsed = old.collapsed;
        if new_t.labels.is_empty() && !old.labels.is_empty() {
            new_t.labels = old.labels.clone();
        }
    }
    for c in &mut new_t.children {
        reconcile_topic(c, prev_root, prev_by_title);
    }
}

fn parse_markdown(code: &str, base: Option<&Sheet>) -> LiveCodeResult {
    let mut warnings = Vec::new();
    let mut sheet = base
        .cloned()
        .unwrap_or_else(|| Sheet::new("画布 1", Topic::new("中心主题")));
    sheet.root.children.clear();
    sheet.root.notes.clear();

    let lines: Vec<&str> = code.lines().collect();
    let mut idx = 0usize;

    // Optional YAML frontmatter
    if lines.first().is_some_and(|l| l.trim() == "---") {
        idx = 1;
        while idx < lines.len() && lines[idx].trim() != "---" {
            let line = lines[idx].trim();
            if let Some((k, v)) = line.split_once(':') {
                let key = k.trim().to_ascii_lowercase();
                let val = v.trim();
                match key.as_str() {
                    "skeleton" | "structure" => {
                        if let Some(s) = Skeleton::from_str_loose(val) {
                            sheet.skeleton = s;
                        } else {
                            warnings.push(format!("未识别骨架 '{val}'，保持当前骨架"));
                        }
                    }
                    "theme" => sheet.theme = val.to_string(),
                    "rainbow" => sheet.options.rainbow = val != "false",
                    "compact" => sheet.options.compact = val == "true",
                    _ => {}
                }
            }
            idx += 1;
        }
        if idx < lines.len() {
            idx += 1;
        }
    }

    let label_re = Regex::new(r"^(.*?)\s*\(([^()]+)\)\s*$").unwrap();
    let mut root_set = false;
    // Stack of (depth_rank, path_indices_from_root)
    let mut stack: Vec<(usize, Vec<usize>)> = Vec::new();
    let mut last_path: Option<Vec<usize>> = None;

    while idx < lines.len() {
        let raw = lines[idx];
        let trimmed = raw.trim();
        idx += 1;
        if trimmed.is_empty() {
            continue;
        }
        if let Some(quote) = trimmed.strip_prefix('>') {
            let q = quote.trim_start();
            if let Some(ref path) = last_path {
                if let Some(target) = topic_at_path_mut(&mut sheet.root, path) {
                    if q.starts_with('$') && q.ends_with('$') && q.len() > 2 && target.equation.is_none() {
                        target.equation = Some(q.trim_matches('$').trim().to_string());
                    } else {
                        if !target.notes.is_empty() {
                            target.notes.push('\n');
                        }
                        target.notes.push_str(q);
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

        if let Some(h1) = trimmed.strip_prefix("# ") {
            let (title, labels, task) = parse_title_meta(h1.trim(), &label_re);
            sheet.root.title = title;
            sheet.root.labels = labels;
            sheet.root.task = task;
            root_set = true;
            stack.clear();
            last_path = Some(Vec::new());
            continue;
        }

        if let Some(h2) = trimmed.strip_prefix("## ") {
            let (title, labels, task) = parse_title_meta(h2.trim(), &label_re);
            let mut t = Topic::new(title);
            t.labels = labels;
            t.task = task;
            let pos = sheet.root.children.len();
            sheet.root.children.push(t);
            let path = vec![pos];
            stack.clear();
            stack.push((1, path.clone()));
            last_path = Some(path);
            continue;
        }

        if let Some(h3) = trimmed.strip_prefix("### ") {
            let (title, labels, task) = parse_title_meta(h3.trim(), &label_re);
            let mut t = Topic::new(title);
            t.labels = labels;
            t.task = task;
            let parent_path = stack
                .iter()
                .rev()
                .find(|(r, _)| *r < 2)
                .map(|(_, p)| p.clone())
                .unwrap_or_default();
            let path = push_at_path(&mut sheet.root, &parent_path, t);
            stack.retain(|(r, _)| *r < 2);
            stack.push((2, path.clone()));
            last_path = Some(path);
            continue;
        }

        // Bullet list item (`- ` or `* `)
        let leading_spaces = raw.len() - raw.trim_start_matches([' ', '\t']).len();
        if let Some(item) = trimmed.strip_prefix("- ").or_else(|| trimmed.strip_prefix("* ")) {
            let list_depth = leading_spaces / 2;
            let has_h2 = stack.first().is_some_and(|(r, _)| *r == 1);
            let rank = if has_h2 { 2 + list_depth } else { 1 + list_depth };
            let (title, labels, task) = parse_title_meta(item.trim(), &label_re);
            let mut t = Topic::new(title);
            t.labels = labels;
            t.task = task;

            while stack.last().is_some_and(|(r, _)| *r >= rank) {
                stack.pop();
            }
            let parent_path = stack.last().map(|(_, p)| p.clone()).unwrap_or_default();
            let path = push_at_path(&mut sheet.root, &parent_path, t);
            stack.push((rank, path.clone()));
            last_path = Some(path);
            continue;
        }

        if !root_set {
            sheet.root.title = trimmed.to_string();
            root_set = true;
            last_path = Some(Vec::new());
        }
    }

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

    if let Some(caps) = label_re.captures(s) {
        let title = caps.get(1).map(|m| m.as_str().trim()).unwrap_or(s);
        let tags_raw = caps.get(2).map(|m| m.as_str()).unwrap_or("");
        let labels: Vec<String> = tags_raw
            .split([',', '，'])
            .map(|x| x.trim().to_string())
            .filter(|x| !x.is_empty())
            .collect();
        if !title.is_empty() && !labels.is_empty() {
            return (title.to_string(), labels, task);
        }
    }
    (s.to_string(), Vec::new(), task)
}

fn parse_mermaid(code: &str, base: Option<&Sheet>) -> LiveCodeResult {
    let mut warnings = Vec::new();
    let mut sheet = base
        .cloned()
        .unwrap_or_else(|| Sheet::new("画布 1", Topic::new("中心主题")));
    sheet.root.children.clear();

    let mut in_mindmap = false;
    let mut root_indent: Option<usize> = None;
    let mut stack: Vec<(usize, Vec<usize>)> = Vec::new();

    for raw in code.lines() {
        let trimmed = raw.trim();
        if trimmed.is_empty() || trimmed.starts_with("```") {
            continue;
        }
        if let Some(comment) = trimmed.strip_prefix("%%") {
            if let Some((k, v)) = comment.split_once(':') {
                match k.trim().to_ascii_lowercase().as_str() {
                    "skeleton" => {
                        if let Some(s) = Skeleton::from_str_loose(v.trim()) {
                            sheet.skeleton = s;
                        }
                    }
                    "theme" => sheet.theme = v.trim().to_string(),
                    _ => {}
                }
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
        t.style.shape = shape;
        let path = push_at_path(&mut sheet.root, &parent_path, t);
        stack.push((indent, path));
    }

    if !in_mindmap {
        warnings.push("未检测到 `mindmap` 头部声明".to_string());
    }

    LiveCodeResult {
        sheet,
        format: LiveCodeFormat::Mermaid,
        warnings,
    }
}

fn parse_mermaid_node_text(raw: &str) -> (String, String) {
    let s = raw.strip_prefix("root").unwrap_or(raw).trim();
    if let Some(inner) = s.strip_prefix("((").and_then(|x| x.strip_suffix("))")) {
        return (inner.trim().to_string(), "ellipse".to_string());
    }
    if let Some(inner) = s.strip_prefix("{{").and_then(|x| x.strip_suffix("}}")) {
        return (inner.trim().to_string(), "hexagon".to_string());
    }
    if let Some(inner) = s.strip_prefix(')').and_then(|x| x.strip_suffix('(')) {
        return (inner.trim().to_string(), "cloud".to_string());
    }
    if let Some(inner) = s.strip_prefix('[').and_then(|x| x.strip_suffix(']')) {
        return (inner.trim().to_string(), "rectangle".to_string());
    }
    if let Some(inner) = s.strip_prefix('(').and_then(|x| x.strip_suffix(')')) {
        return (inner.trim().to_string(), "rounded".to_string());
    }
    (s.to_string(), "rounded".to_string())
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
