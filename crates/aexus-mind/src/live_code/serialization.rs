//! Stable Markdown and Mermaid projections of the editable sheet.

use super::reconciliation::count_titles;
use super::syntax::{json_string, mermaid_shape};
use super::LiveCodeFormat;
use crate::model::{Sheet, Skeleton, Topic};
use std::collections::HashMap;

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
    if title.is_empty() || title.trim() != title || title.starts_with(['"', '[']) || title.ends_with(')') || title.contains(['\n', '\r']) || title.contains(" @labels") || title.contains(" @task") || title.contains(" @markers") || title.ends_with(']') || title.contains(" <!-- aexus-id:") {
        s.push_str(&json_string(title));
    } else {
        s.push_str(title);
    }
    if topic.labels.iter().any(|label| label.is_empty() || label.contains([',', '，', '(', ')', '"', '\n', '\r']) || label.trim() != label) {
        s.push_str(&format!(" @labels{}", serde_json::json!(topic.labels)));
    } else if !topic.labels.is_empty() {
        s.push_str(&format!(" ({})", topic.labels.join(", ")));
    }
    if let Some(task) = &topic.task {
        if !(0..=100).contains(&task.progress) || !task.native_fields.is_empty() {
            s.push_str(&format!(" @task{}", crate::native_task_value(task)));
        } else if task.start.is_some() || task.due.is_some() || !task.assignee.is_empty() || (1..100).contains(&task.progress) {
            let mut detail = vec![format!("{}%",task.progress)];
            if let Some(due) = &task.due { detail.push(format!("due: {due}")); }
            if let Some(start) = &task.start { detail.push(format!("start: {start}")); }
            if !task.assignee.is_empty() { detail.push(format!("@{}",task.assignee)); }
            if detail.iter().any(|v| v.contains([',',']','\n'])) {
                s.push_str(&format!(" @task{}",crate::native_task_value(task)));
            } else { s.push_str(&format!(" [{}]",detail.join(", "))); }
        }
    }
    if !topic.markers.is_empty() {
        s.push_str(&format!(" @markers{}", serde_json::json!(topic.markers)));
    }
    // A duplicate label has no unique textual identity after a reparent. Carry its
    // existing ID in a Markdown comment; ordinary unambiguous outlines stay uncluttered.
    if counts.get(title).copied().unwrap_or(0) > 1 {
        s.push_str(&format!(" <!-- aexus-id:{} -->",json_string(&topic.id)));
    }
    s
}


fn write_md_meta_blocks(out: &mut String, topic: &Topic, indent: &str) {
    if !topic.notes.is_empty() {
        for line in topic.notes.split('\n') {
            if line.trim_start().starts_with("**Callout:**") || line.strip_prefix('\\').is_some_and(|s| serde_json::from_str::<String>(s).is_ok())
                || line.trim() != line {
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

