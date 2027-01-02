//! Markdown and Mermaid grammars build a new tree while retaining canvas state.

#[path = "parsing/clipboard_inline.rs"]
mod clipboard_inline;
#[path = "parsing/clipboard_mermaid.rs"]
mod clipboard_mermaid;

use super::reconciliation::identity_resolver;
use super::syntax::{parse_mermaid_node_text, unquote};
use super::{LiveCodeFormat, LiveCodeResult};
use crate::model::{Sheet, Skeleton, TaskInfo, Topic, Workbook};
use regex::Regex;
use std::sync::OnceLock;

// Reserve rank space for indented list items beneath each Markdown heading.
const HEADING_RANK_STRIDE: usize = 1024;
const TAB_INDENT_WIDTH: usize = 4;

// The opening YAML block configures every sheet. Horizontal rules in notes, fenced
// code, and display math remain content; only a standalone rule in the body splits sheets.
pub(super) fn markdown_sheet_inputs(code: &str) -> Vec<String> {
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
            let marker = if line.starts_with("```") { '`' } else { '~' };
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

/// Live edits replace the attached tree. Copy only the canvas state that the grammar
/// does not rebuild, and keep the old root available for matching topic identities.
fn editing_sheet(base: Option<&Sheet>) -> Sheet {
    let root = Topic::new("中心主题");
    let Some(sheet) = base else { return Sheet::new("", root) };
    Sheet {
        id: sheet.id.clone(),
        title: sheet.title.clone(),
        root,
        floating: sheet.floating.clone(),
        skeleton: sheet.skeleton,
        theme: sheet.theme.clone(),
        options: sheet.options.clone(),
        relationships: sheet.relationships.clone(),
        boundaries: sheet.boundaries.clone(),
        summaries: sheet.summaries.clone(),
        numbering_style: sheet.numbering_style.clone(),
        global_font: sheet.global_font.clone(),
        allow_overlap: sheet.allow_overlap,
        show_legend: sheet.show_legend,
        tapered_default: sheet.tapered_default,
        foreign_id: sheet.foreign_id.clone(),
        extras: sheet.extras.clone(),
        native_fields: sheet.native_fields.clone(),
    }
}


pub(super) fn parse_markdown(code: &str, base: Option<&Sheet>) -> LiveCodeResult {
    parse_markdown_tree(code, base, false)
}

/// Parse a clipboard body into actual roots. The private root is a container
/// created by this mode, never an authored topic identified by its title.
pub(crate) fn parse_markdown_roots(code: &str) -> Vec<Topic> {
    parse_markdown_tree(code, None, true).sheet.root.children
}

fn parse_markdown_tree(code: &str, base: Option<&Sheet>, forest: bool) -> LiveCodeResult {
    let mut warnings = Vec::new();
    let mut sheet = editing_sheet(base);
    let mut resolve_id = identity_resolver(base);

    let lines: Vec<&str> = code.lines().collect();
    let mut idx = 0usize;

    // Optional YAML frontmatter
    if !forest && lines.first().is_some_and(|l| l.trim() == "---") {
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

    static LABEL_SUFFIX: OnceLock<Option<Regex>> = OnceLock::new();
    let label_re = if forest { None } else {
        LABEL_SUFFIX.get_or_init(|| Regex::new(r"^(.*?)\s*\(([^()]+)\)\s*$").ok()).as_ref()
    };
    if !forest && label_re.is_none() {
        warnings.push("标题标签解析器不可用；已保留原始标题".to_owned());
    }
    let mut fence: Option<String> = None;
    let mut math_lines: Option<Vec<String>> = None;
    let mut in_callout = false;
    let mut heading_rank = 0usize;
    let mut list_levels: Vec<(usize, usize)> = Vec::new();
    let mut root_set = false;
    // Stack of (depth_rank, path_indices_from_root)
    let mut stack: Vec<(usize, Vec<usize>)> = Vec::new();
    let mut last_path: Option<Vec<usize>> = None;
    // Notes can only attach to the latest topic. Separate empty lines without
    // cloning and hashing every topic ID or merging duplicate pasted hints.
    let mut written_notes = false;

    fn append_note(target:&mut Topic, written:&mut bool, line:&str) {
        if *written { target.notes.push('\n'); }
        *written = true;
        target.notes.push_str(line);
    }
    fn append_callout(target: &mut Topic, line: &str) {
        let value = target.callout.get_or_insert_with(String::new);
        if !value.is_empty() { value.push('\n'); }
        value.push_str(line);
    }
    while idx < lines.len() {
        let raw = lines[idx];
        let trimmed = raw.trim();
        idx += 1;
        // Leading fenced/math blocks have no topic to annotate in a forest.
        if forest && last_path.is_none() {
            if let Some(delimiter) = &fence {
                if trimmed.starts_with(delimiter) { fence = None; }
                continue;
            }
            if trimmed == "$$" {
                if math_lines.is_some() { math_lines = None; }
                else { math_lines = Some(Vec::new()); }
                continue;
            }
            if math_lines.is_some() { continue; }
            if trimmed.len() > 4 && trimmed.starts_with("$$") && trimmed.ends_with("$$") { continue; }
            if trimmed.starts_with("~~~") || trimmed.starts_with("```") {
                let mark = if trimmed.starts_with("```") { '`' } else { '~' };
                fence = Some(mark.to_string().repeat(3));
                continue;
            }
        }
        if let Some(target) = last_path.as_deref().and_then(|p| topic_at_path_mut(&mut sheet.root,p)) {
            if fence.is_some() || (math_lines.is_none()
                && (trimmed.starts_with("~~~") || trimmed.starts_with("```"))) {
                let closes = fence.as_deref().is_some_and(|delimiter| {
                    trimmed.starts_with(delimiter) && (forest ||
                        trimmed.bytes().all(|b| b == delimiter.as_bytes()[0]))
                });
                let note = if fence.is_none() || closes { trimmed } else { raw };
                append_note(target, &mut written_notes, note);
                in_callout = false;
                if closes {
                    fence = None;
                } else if fence.is_none() {
                    let mark = if trimmed.starts_with("```") { '`' } else { '~' };
                    fence = Some(if forest { mark.to_string().repeat(3) }
                        else { trimmed.chars().take_while(|c| *c == mark).collect() });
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
            if let Some(lines) = &mut math_lines {
                lines.push(if forest { trimmed.to_owned() } else { raw.to_owned() });
                continue;
            }
            if let Some(body) = trimmed.strip_prefix("$$").and_then(|s| s.strip_suffix("$$"))
                .filter(|_| !forest || trimmed.len() > 4) {
                in_callout = false;
                if !forest || !body.trim().is_empty() { target.equation = Some(body.trim().to_owned()); }
                continue;
            }
        }
        if trimmed.is_empty() { in_callout = false; continue; }
        if let Some(quote) = trimmed.strip_prefix('>') {
            let q = quote.trim_start();
            if let Some(ref path) = last_path {
                if let Some(target) = topic_at_path_mut(&mut sheet.root, path) {
                    if forest {
                        if let Some(value) = q.strip_prefix("**Callout:**") {
                            in_callout = true;
                            target.callout = Some(value.trim().to_owned());
                        } else if let Some(value) = clipboard_inline::alert(q) {
                            in_callout = true;
                            append_callout(target, &value);
                        } else if in_callout { append_callout(target, q); }
                        else { append_note(target, &mut written_notes, q); }
                    } else if let Some(literal) = q.strip_prefix('\\').and_then(|s| serde_json::from_str::<String>(s).ok()) {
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

        in_callout = false;
        if forest && trimmed.to_ascii_lowercase().starts_with("callout:") {
            if let Some(target) = last_path.as_deref().and_then(|path| topic_at_path_mut(&mut sheet.root, path)) {
                let value = trimmed["callout:".len()..].trim();
                if !value.is_empty() { append_callout(target, value); }
                continue;
            }
        }
        if forest && matches!(trimmed, "-" | "*" | "+") { continue; }
        let marks = trimmed.bytes().take_while(|&c| c == b'#').count();
        let heading = (1..=6).contains(&marks) && (trimmed.as_bytes().get(marks) == Some(&b' ')
            || (forest && (trimmed.len() == marks || trimmed.as_bytes().get(marks) == Some(&b'\t'))));
        let bullet = trimmed.strip_prefix("- ").or_else(|| trimmed.strip_prefix("* "))
            .or_else(|| trimmed.strip_prefix("+ ")).or_else(|| {
                let (number, text) = trimmed.split_once(". ")?;
                (!number.is_empty() && if forest { number.chars().all(char::is_numeric) }
                    else { number.bytes().all(|b| b.is_ascii_digit()) }).then_some(text)
            });
        if forest && heading && trimmed[marks..].trim().is_empty() {
            list_levels.clear();
            continue;
        }
        let (text, rank) = if heading {
            heading_rank = if forest { marks } else { marks * HEADING_RANK_STRIDE };
            list_levels.clear();
            (trimmed[marks..].trim(), heading_rank)
        } else if let Some(item) = bullet {
            let width: usize = raw.chars().take_while(|c| *c == ' ' || *c == '\t')
                .map(|c| if c == '\t' { TAB_INDENT_WIDTH } else { 1 }).sum();
            let rank = if forest {
                while list_levels.last().is_some_and(|(indent, _)| *indent >= width) { list_levels.pop(); }
                let level = list_levels.last().map_or(heading_rank.max(1), |(_, level)| *level) + 1;
                list_levels.push((width, level));
                level
            } else { heading_rank + 1 + width };
            (item, rank)
        } else if !root_set && !matches!(trimmed, "-" | "*" | "+" | "#") {
            (trimmed, usize::from(forest))
        } else {
            if let Some(target) = last_path.as_deref().and_then(|p| topic_at_path_mut(&mut sheet.root, p)) {
                append_note(target,&mut written_notes,trimmed);
            }
            continue;
        };
        if forest && text.trim().is_empty() { continue; }
        let hint = if forest { None } else {
            text.strip_suffix(" -->").and_then(|s| s.rsplit_once(" <!-- aexus-id:"))
                .and_then(|(value,id)| serde_json::from_str::<String>(id).ok().map(|id| (value,id)))
        };
        let text = hint.as_ref().map_or(text, |(s,_)| *s);
        let mut topic = if forest { clipboard_inline::topic(text) } else {
            let (title, labels, task, markers) = parse_title_meta(text, label_re);
            let mut topic = Topic::new(title);
            topic.labels = labels;
            topic.task = task;
            topic.markers = markers;
            topic
        };
        written_notes = false;
        if root_set {
            if let Some(id) = hint.and_then(|(_, id)| resolve_id(&id)) {
                topic.id = id;
            }
        }
        if !root_set && !forest {
            sheet.root = topic;
            root_set = true;
            last_path = Some(Vec::new());
            stack.push((rank, Vec::new()));
        } else {
            while stack.len() > usize::from(!forest) && stack.last().is_some_and(|(r, _)| *r >= rank) { stack.pop(); }
            let parent = stack.last().map_or(&[][..], |(_, p)| p.as_slice());
            let path = push_at_path(&mut sheet.root, parent, topic);
            stack.push((rank, path.clone()));
            last_path = Some(path);
            root_set = true;
        }
    }
    if let Some(lines) = math_lines {
        warnings.push("公式缺少结束分隔符 $$".to_owned());
        if let Some(target) = last_path.as_deref().and_then(|p| topic_at_path_mut(&mut sheet.root,p)) {
            let value = lines.join("\n");
            if !forest || !value.trim().is_empty() {
                target.equation = Some(if forest { value.trim().to_owned() } else { value });
            }
        }
    }
    if !root_set {
        warnings.push("尚未输入主题".to_owned());
        if let Some(original) = base { sheet = original.clone(); }
    }

    if !forest && base.is_none() && sheet.title.is_empty() { sheet.title.clone_from(&sheet.root.title); }
    LiveCodeResult {
        sheet,
        format: LiveCodeFormat::Markdown,
        warnings,
    }
}

fn parse_title_meta(
    raw: &str,
    label_re: Option<&Regex>,
) -> (String, Vec<String>, Option<TaskInfo>, Vec<String>) {
    let mut s = raw.trim();
    let mut task = None;
    let mut markers = Vec::new();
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

    if let Some((title, parsed)) = s.rmatch_indices(" @markers").find_map(|(at, key)| {
        serde_json::from_str::<Vec<String>>(&s[at + key.len()..])
            .ok()
            .map(|parsed| (&s[..at], parsed))
    }) {
        markers = parsed;
        s = title.trim_end();
    }
    if let Some((title, parsed)) = s.rmatch_indices(" @task").find_map(|(at, key)| {
        serde_json::from_str::<TaskInfo>(&s[at + key.len()..]).ok().map(|info| (&s[..at], info))
    }) {
        task = Some(parsed);
        s = title.trim_end();
    } else if let Some((title, block)) = s.strip_suffix(']').and_then(|v| v.rsplit_once(" [")) {
        let mut fields = block.split(',').map(str::trim);
        if let Some(progress) = fields.next().and_then(|v| v.strip_suffix('%')?.parse::<i64>().ok()) {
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
    if let Some((title, labels)) = s.rmatch_indices(" @labels").find_map(|(at, key)| {
        serde_json::from_str::<Vec<String>>(&s[at + key.len()..]).ok().map(|labels| (&s[..at], labels))
    }) {
        return (unquote(title.trim_end()), labels, task, markers);
    }
    if let Some(caps) = label_re.and_then(|regex| regex.captures(s)) {
        let title = caps.get(1).map(|m| m.as_str().trim()).unwrap_or(s);
        let tags_raw = caps.get(2).map(|m| m.as_str()).unwrap_or("");
        let labels: Vec<String> = tags_raw
            .split([',', '，'])
            .map(|x| x.trim().to_string())
            .filter(|x| !x.is_empty())
            .collect();
        if !title.is_empty() && !labels.is_empty() {
            return (unquote(title), labels, task, markers);
        }
    }
    (unquote(s), Vec::new(), task, markers)
}

pub(super) fn parse_mermaid(code: &str, base: Option<&Sheet>) -> LiveCodeResult {
    parse_mermaid_tree(code, base, false)
}

/// The clipboard adapter owns fence/header detection and explicit wrapper policy.
pub(crate) fn parse_mermaid_roots(code: &str) -> (Vec<Topic>, Option<String>) {
    let parsed = parse_mermaid_tree(code, None, true);
    let title = (!parsed.sheet.title.is_empty()).then_some(parsed.sheet.title);
    (parsed.sheet.root.children, title)
}

fn parse_mermaid_tree(code: &str, base: Option<&Sheet>, forest: bool) -> LiveCodeResult {
    let mut warnings = Vec::new();
    let mut sheet = editing_sheet(base);
    let mut resolve_id = identity_resolver(base);

    let mut in_mindmap = false;
    let mut next_id: Option<String> = None;
    let mut root_indent: Option<usize> = None;
    let mut stack: Vec<(usize, Vec<usize>)> = Vec::new();

    for raw in code.trim_start_matches('\u{feff}').lines() {
        let trimmed = raw.trim();
        if !forest && in_mindmap && trimmed.starts_with("```") {
            break;
        }
        if trimmed.is_empty() {
            continue;
        }
        if let Some(comment) = trimmed.strip_prefix("%%") {
            if let Some((k, v)) = comment.split_once(':') {
                if !forest && k.trim() == "aexus-id" { next_id = serde_json::from_str(v.trim()).ok(); }
                else if forest && k.trim().eq_ignore_ascii_case("title") {
                    let title = clipboard_mermaid::directive_title(v);
                    if !title.is_empty() { sheet.title = title; }
                } else { apply_directive(&mut sheet, k, v, &mut warnings); }
            }
            continue;
        }
        if trimmed == "mindmap" && (!forest || !in_mindmap) {
            in_mindmap = true;
            continue;
        }
        if !in_mindmap {
            continue;
        }

        if trimmed.starts_with(":::") { continue; }
        if let Some(specification) = trimmed.strip_prefix("::icon(").and_then(|s| s.strip_suffix(')')) {
            if let Some(marker) = clipboard_mermaid::marker(specification) {
                if let Some((_, path)) = stack.last() {
                    if let Some(target) = topic_at_path_mut(&mut sheet.root, path) {
                        if !target.markers.iter().any(|value| value == marker) { target.markers.push(marker.into()); }
                    }
                }
            }
            continue;
        }
        let indent: usize = raw.chars().take_while(|c| matches!(*c, ' ' | '\t'))
            .map(|c| if c == '\t' { TAB_INDENT_WIDTH } else { 1 }).sum();
        let (title, shape, markers) = if forest { clipboard_mermaid::node(trimmed) } else {
            let inline = trimmed.rsplit_once("::icon(").and_then(|(node, tail)| {
                let spec = tail.strip_suffix(')')?;
                if spec.contains(['(', ')', '"']) { return None; }
                Some((node.trim_end(), clipboard_mermaid::marker(spec)))
            });
            let (node, marker) = inline.unwrap_or((trimmed, None));
            let (title, shape) = parse_mermaid_node_text(node);
            (title, shape, marker.into_iter().map(str::to_owned).collect())
        };
        if forest && title.is_empty() { continue; }
        if root_indent.is_none() {
            root_indent = Some(indent);
            if !forest {
                next_id = None;
                sheet.root.markers = markers;
                sheet.root.title = title;
                sheet.root.style.shape = shape;
                stack.push((indent, Vec::new()));
                continue;
            }
        }

        while stack.len() > usize::from(!forest) && stack.last().is_some_and(|(ind, _)| *ind >= indent) {
            stack.pop();
        }
        let parent_path = stack.last().map_or(&[][..], |(_, path)| path.as_slice());
        let mut t = Topic::new(title);
        if let Some(id) = next_id.take().and_then(|id| resolve_id(&id)) {
            t.id = id;
        }
        t.style.shape = shape;
        t.markers = markers;
        let path = push_at_path(&mut sheet.root, parent_path, t);
        stack.push((indent, path));
    }

    if root_indent.is_none() {
        if let Some(previous) = base { sheet = previous.clone(); }
        warnings.push("未检测到 `mindmap` 头部声明".to_string());
    }

    if !forest && base.is_none() && sheet.title.is_empty() { sheet.title.clone_from(&sheet.root.title); }
    LiveCodeResult {
        sheet,
        format: LiveCodeFormat::Mermaid,
        warnings,
    }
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
