//! Native text-paste selection: structured subtrees, then literal indented lines.

#[path = "text/flowchart.rs"]
mod flowchart;

use crate::live_code::{parse_markdown_roots, parse_mermaid_roots};
use crate::model::Topic;
use anyhow::Result;
use std::borrow::Cow;

const TAB_COLUMNS: usize = 4;

/// Parse the complete native text fallback into fresh topic identities.
/// Markdown returns its real siblings; Mermaid returns its explicit primary
/// diagram root. Plain lines keep literal titles and their indentation forest.
pub fn parse_clipboard_forest(text: &str) -> Result<Vec<Topic>> {
    let text = normalize_newlines(text);
    if text.trim().is_empty() {
        return Ok(Vec::new());
    }
    if detects_mermaid(&text) {
        let lines = mermaid_lines(&text);
        let first = lines.iter().map(|line| line.trim())
            .find(|line| !line.is_empty() && !line.starts_with("%%"));
        if first.is_some_and(flowchart::is_header) {
            return Ok(flowchart::parse(&lines));
        }
        let mut code = String::from("mindmap\n");
        let mut content_started = false;
        for line in lines {
            let trimmed = line.trim();
            if trimmed.is_empty() || trimmed.starts_with("%%") {
                code.push_str(line);
                code.push('\n');
                continue;
            }
            if !content_started {
                content_started = true;
                if is_mindmap_header(trimmed) {
                    continue;
                }
            }
            code.push_str(line);
            code.push('\n');
        }
        let (mut roots, title) = parse_mermaid_roots(&code);
        if roots.len() == 1 {
            if let Some(root) = roots.pop() {
                return Ok(vec![root]);
            }
        }
        let fallback = if roots.is_empty() { "Central Topic" } else { "Sheet 1" };
        return Ok(vec![Topic::with_children(title.unwrap_or_else(|| fallback.into()), roots)]);
    }
    if text.lines().any(has_markdown_structure) {
        let body = strip_frontmatter(&text);
        let roots = parse_markdown_roots(&body);
        if !roots.is_empty() {
            return Ok(roots);
        }
    }
    Ok(outline_topics(&text))
}

fn normalize_newlines(text: &str) -> Cow<'_, str> {
    if text.contains('\r') {
        Cow::Owned(text.replace("\r\n", "\n").replace('\r', "\n"))
    } else {
        Cow::Borrowed(text)
    }
}

fn is_mindmap_header(line: &str) -> bool {
    let lower = line.to_ascii_lowercase();
    let Some(rest) = lower.strip_prefix("mindmap") else { return false };
    rest.is_empty() || (rest.starts_with([' ', '\t'])
        && (rest.trim().is_empty() || rest.trim_start().starts_with("%%")))
}

fn detects_mermaid(text: &str) -> bool {
    let mut mermaid_fence = false;
    for raw in text.lines() {
        let line = raw.trim();
        if line.is_empty() { continue; }
        if let Some(language) = line.strip_prefix("```") {
            if language.trim().eq_ignore_ascii_case("mermaid") {
                mermaid_fence = true;
                continue;
            }
            if mermaid_fence { break; }
            continue;
        }
        if line.starts_with("%%") { continue; }
        return mermaid_fence || is_mindmap_header(line);
    }
    mermaid_fence
}

fn mermaid_lines(text: &str) -> Vec<&str> {
    let mut lines = Vec::new();
    let mut inside_fence = false;
    let mut saw_fence = false;
    for line in text.lines() {
        if let Some(language) = line.trim().strip_prefix("```") {
            if inside_fence { break; }
            if language.trim().is_empty() || language.trim().eq_ignore_ascii_case("mermaid") {
                inside_fence = true;
                saw_fence = true;
                continue;
            }
        }
        if !saw_fence || inside_fence { lines.push(line); }
    }
    lines
}

fn has_markdown_structure(line: &str) -> bool {
    let line = line.trim();
    let marks = line.bytes().take_while(|byte| *byte == b'#').count();
    if (1..=6).contains(&marks)
        && (line.len() == marks || matches!(line.as_bytes().get(marks), Some(b' ' | b'\t'))) {
        return true;
    }
    if ["- ", "* ", "+ "].iter().any(|prefix| line.starts_with(*prefix)) { return true; }
    line.split_once(". ").is_some_and(|(number, _)| {
        !number.is_empty() && number.chars().all(char::is_numeric)
    })
}

fn strip_frontmatter(text: &str) -> String {
    let lines: Vec<_> = text.lines().collect();
    if let Some(first) = lines.iter().position(|line| !line.trim().is_empty()) {
        if lines[first].trim() == "---" {
            if let Some(end) = lines.iter().enumerate().skip(first + 1)
                .find_map(|(index, line)| (line.trim() == "---").then_some(index)) {
                return lines[end + 1..].join("\n");
            }
        }
    }
    text.to_owned()
}

fn outline_topics(text: &str) -> Vec<Topic> {
    let mut roots = Vec::new();
    let mut stack: Vec<(usize, Topic)> = Vec::new();
    for line in text.split(['\n', '\u{000b}', '\u{000c}', '\u{0085}', '\u{2028}', '\u{2029}']) {
        let mut indent = 0;
        for character in line.chars() {
            match character {
                ' ' => indent += 1,
                '\t' => indent += TAB_COLUMNS - indent % TAB_COLUMNS,
                _ => break,
            }
        }
        let title = line.trim();
        if title.is_empty() { continue; }
        while stack.last().is_some_and(|(prior, _)| *prior >= indent) {
            finish_topic(&mut stack, &mut roots);
        }
        stack.push((indent, Topic::new(title)));
    }
    while !stack.is_empty() { finish_topic(&mut stack, &mut roots); }
    roots
}

fn finish_topic(stack: &mut Vec<(usize, Topic)>, roots: &mut Vec<Topic>) {
    let Some((_, topic)) = stack.pop() else { return };
    if let Some((_, parent)) = stack.last_mut() { parent.children.push(topic); }
    else { roots.push(topic); }
}

#[cfg(test)]
#[path = "text/tests.rs"]
mod tests;
