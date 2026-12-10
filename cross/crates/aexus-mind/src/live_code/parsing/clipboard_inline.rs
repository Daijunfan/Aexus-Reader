//! Native Markdown topic metadata, isolated from the live editor's wire grammar.

use crate::model::{TaskInfo, Topic};
use regex::Regex;
use std::ops::Range;
use std::sync::OnceLock;

#[derive(Clone, Copy)]
enum Token {
    Priority,
    Due,
    Assignee,
    Tag,
}

fn pattern(token: Token) -> Option<&'static Regex> {
    static PRIORITY: OnceLock<Option<Regex>> = OnceLock::new();
    static DUE: OnceLock<Option<Regex>> = OnceLock::new();
    static ASSIGNEE: OnceLock<Option<Regex>> = OnceLock::new();
    static TAG: OnceLock<Option<Regex>> = OnceLock::new();
    let (cell, expression) = match token {
        Token::Priority => (&PRIORITY, r"\[[Pp]([1-7])\]"),
        Token::Due => (&DUE, r"(?:^|\s)due:(\d{4}-\d{2}-\d{2})"),
        Token::Assignee => (&ASSIGNEE, r"(?:^|\s)@([A-Za-z0-9_\-.]+)"),
        Token::Tag => (&TAG, r"(?:^|\s)#([\p{L}\p{N}_\-]+)"),
    };
    cell.get_or_init(|| Regex::new(expression).ok()).as_ref()
}

fn escaped(text: &str, at: usize) -> bool {
    text.as_bytes()[..at].iter().rev().take_while(|byte| **byte == b'\\').count() % 2 == 1
}

fn unescaped(text: &str, target: char, from: usize) -> Option<usize> {
    text.char_indices().filter(|(at, _)| *at >= from)
        .find_map(|(at, value)| (value == target && !escaped(text, at)).then_some(at))
}

fn unescape(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    let mut escape = false;
    for character in text.chars() {
        if escape { out.push(character); escape = false; }
        else if character == '\\' { escape = true; }
        else { out.push(character); }
    }
    if escape { out.push('\\'); }
    out
}

fn paren_ranges(text: &str) -> Vec<Range<usize>> {
    let mut stack = Vec::new();
    let mut ranges = Vec::new();
    for (at, character) in text.char_indices() {
        if !matches!(character, '(' | ')') || escaped(text, at) { continue; }
        if character == '(' { stack.push(at); }
        else if character == ')' {
            if let Some(start) = stack.pop() { ranges.push(start..at + 1); }
        }
    }
    ranges
}

fn take_tokens(text: &str, token: Token) -> (String, Vec<String>) {
    let Some(regex) = pattern(token) else { return (text.to_owned(), Vec::new()) };
    let parens = if matches!(token, Token::Tag) { paren_ranges(text) } else { Vec::new() };
    let mut ranges = Vec::new();
    let mut values = Vec::new();
    for capture in regex.captures_iter(text) {
        let (Some(whole), Some(value)) = (capture.get(0), capture.get(1)) else { continue };
        let valid = if matches!(token, Token::Priority) {
            whole.start() == 0 || text.as_bytes()[whole.start() - 1] != b'\\'
        } else {
            text[whole.end()..].chars().next().is_none_or(|next| {
                next.is_whitespace() || (!matches!(token, Token::Tag) && matches!(next, ',' | ')'))
            })
        };
        if !valid || parens.iter().any(|range| range.start <= whole.start() && whole.end() <= range.end) {
            continue;
        }
        ranges.push(whole.range());
        values.push(value.as_str().to_owned());
    }
    let mut result = String::with_capacity(text.len());
    let mut copied = 0;
    for range in ranges {
        result.push_str(&text[copied..range.start]);
        copied = range.end;
    }
    result.push_str(&text[copied..]);
    (result, values)
}

fn split_unescaped(text: &str) -> Vec<&str> {
    let mut values = Vec::new();
    let mut start = 0;
    for (at, character) in text.char_indices() {
        if character == ',' && !escaped(text, at) {
            values.push(&text[start..at]);
            start = at + 1;
        }
    }
    values.push(&text[start..]);
    values
}

fn iso_date(text: &str) -> bool {
    let parts: Vec<_> = text.split('-').filter(|part| !part.is_empty()).collect();
    parts.len() == 3 && parts[0].chars().count() == 4
        && parts[1].chars().count() == 2 && parts[2].chars().count() == 2
        && parts.iter().all(|part| part.chars().all(char::is_numeric))
}

fn push_unique(values: &mut Vec<String>, value: String) {
    if !values.contains(&value) { values.push(value); }
}

#[derive(Default)]
struct Metadata {
    task: Option<TaskInfo>,
    labels: Vec<String>,
    markers: Vec<String>,
}

impl Metadata {
    fn extract(&mut self, text: &str, allow_leading_group: bool) -> String {
        let ended_with_paren = text.trim_end().ends_with(')');
        let (mut working, priority) = take_tokens(text, Token::Priority);
        let extracted_priority = !priority.is_empty();
        for value in priority { push_unique(&mut self.markers, format!("priority-{value}")); }
        for token in [Token::Due, Token::Assignee, Token::Tag] {
            let (next, values) = take_tokens(&working, token);
            working = next;
            for value in values {
                match token {
                    Token::Due => self.task.get_or_insert_with(TaskInfo::default).due = Some(value),
                    Token::Assignee => self.task.get_or_insert_with(TaskInfo::default).assignee = value,
                    Token::Tag => push_unique(&mut self.labels, value),
                    Token::Priority => {}
                }
            }
        }
        working = working.trim().to_owned();
        if working.ends_with(')') && !escaped(&working, working.len() - 1) {
            let open = working.rfind(" (").map(|at| at + 1)
                .or_else(|| working.starts_with('(').then_some(0));
            if let Some(open) = open.filter(|at| !escaped(&working, *at) && (allow_leading_group || *at > 0)) {
                let inner = &working[open + 1..working.len() - 1];
                if !inner.is_empty() && unescaped(inner, '(', 0).is_none() && unescaped(inner, ')', 0).is_none() {
                    let values: Vec<_> = split_unescaped(inner).into_iter().map(str::trim)
                        .filter(|value| !value.is_empty()).collect();
                    let explicit = |value: &&str| value.to_ascii_lowercase().starts_with("due:")
                        || iso_date(value) || (value.starts_with('@') && value.len() > 1)
                        || (value.starts_with('#') && value.len() > 1);
                    if !values.is_empty() && (allow_leading_group || values.len() >= 2
                        || values.iter().all(explicit) || (extracted_priority && ended_with_paren)) {
                        for value in values {
                            if value.to_ascii_lowercase().starts_with("due:") {
                                self.task.get_or_insert_with(TaskInfo::default).due = Some(unescape(value[4..].trim()));
                            } else if iso_date(value) {
                                self.task.get_or_insert_with(TaskInfo::default).due = Some(value.to_owned());
                            } else if let Some(assignee) = value.strip_prefix('@').filter(|value| !value.is_empty()) {
                                self.task.get_or_insert_with(TaskInfo::default).assignee = unescape(assignee);
                            } else if let Some(label) = value.strip_prefix('#').filter(|value| !value.is_empty()) {
                                let label = unescape(label.trim());
                                if !label.is_empty() { push_unique(&mut self.labels, label); }
                            } else { push_unique(&mut self.labels, unescape(value)); }
                        }
                        working.truncate(open);
                        working = working.trim().to_owned();
                    }
                }
            }
        }
        working.replace("  ", " ").trim().to_owned()
    }
}

pub(super) fn topic(raw: &str) -> Topic {
    let mut text = raw.trim().to_owned();
    let mut metadata = Metadata::default();
    if let Some(rest) = text.strip_prefix("[x] ").or_else(|| text.strip_prefix("[X] ")) {
        metadata.task = Some(TaskInfo { progress: 100, ..TaskInfo::default() });
        text = rest.trim().to_owned();
    } else if let Some(rest) = text.strip_prefix("[ ] ") {
        metadata.task = Some(TaskInfo { progress: 0, ..TaskInfo::default() });
        text = rest.trim().to_owned();
    }
    if text.ends_with(']') && !escaped(&text, text.len() - 1) {
        if let Some(open) = text.char_indices().rev()
            .find_map(|(at, character)| (character == '[' && !escaped(&text, at)).then_some(at)) {
            let mut fields = text[open + 1..text.len() - 1].split(',')
                .filter(|value| !value.is_empty()).map(str::trim);
            if let Some(progress) = fields.next().and_then(|value| value.strip_suffix('%')?.parse::<i64>().ok()) {
                let task = metadata.task.get_or_insert_with(TaskInfo::default);
                task.progress = progress.clamp(0, 100);
                for field in fields {
                    if field.to_ascii_lowercase().starts_with("due:") { task.due = Some(field[4..].trim().into()); }
                    else if let Some(assignee) = field.strip_prefix('@') { task.assignee = assignee.to_owned(); }
                }
                text.truncate(open);
                text = text.trim().to_owned();
            }
        }
    }
    let link_parts = text.starts_with('[').then(|| unescaped(&text, ']', 1)).flatten()
        .filter(|close| text.as_bytes().get(*close + 1) == Some(&b'('))
        .and_then(|close| unescaped(&text, ')', close + 2).map(|end| (close, end)));
    let (title, link) = if let Some((close, end)) = link_parts {
        let mut title = text[1..close].to_owned();
        let link = text[close + 2..end].to_owned();
        let remainder = metadata.extract(text[end + 1..].trim(), true);
        if !remainder.is_empty() { title.push(' '); title.push_str(&remainder); }
        (title, Some(link))
    } else { (metadata.extract(&text, false), None) };
    let mut topic = Topic::new(unescape(&title));
    topic.link = link;
    topic.task = metadata.task;
    topic.labels = metadata.labels;
    topic.markers = metadata.markers;
    topic
}

pub(super) fn alert(text: &str) -> Option<String> {
    let upper = text.to_ascii_uppercase();
    for prefix in ["[!NOTE]", "[!TIP]", "[!IMPORTANT]", "[!WARNING]", "[!CAUTION]"] {
        if upper.starts_with(prefix) {
            let rest = text[prefix.len()..].trim();
            return Some(if rest.is_empty() { prefix[2..prefix.len() - 1].into() } else { rest.into() });
        }
    }
    None
}
