use regex::Regex;
use serde::{Deserialize, Serialize};
use std::collections::BTreeSet;
use std::sync::OnceLock;

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ClozeToken {
    pub index: usize,
    /// UTF-8 byte range in the original text, suitable for Rust slicing.
    pub start: usize,
    pub end: usize,
    pub answer: String,
    pub hint: Option<String>,
}

pub fn parse_cloze_tokens(text: &str) -> Vec<ClozeToken> {
    static BRACES: OnceLock<Regex> = OnceLock::new();
    static HIGHLIGHT: OnceLock<Regex> = OnceLock::new();
    static SPAN: OnceLock<Regex> = OnceLock::new();
    static CLASS: OnceLock<Regex> = OnceLock::new();
    let braces = BRACES.get_or_init(|| Regex::new(r"\{\{(?:[cC]([1-9][0-9]{0,2})::)?([^{}]+)\}\}").unwrap());
    let highlights = HIGHLIGHT.get_or_init(|| Regex::new(r"==([^=\r\n]+)==").unwrap());
    let spans = SPAN.get_or_init(|| Regex::new(r"(?is)<span\b([^>]*)>([^<>]+)</span\s*>").unwrap());
    let classes = CLASS.get_or_init(|| Regex::new(r#"(?i)\bclass\s*=\s*(?:"([^"]+)"|'([^']+)')"#).unwrap());

    let mut candidates = Vec::new();
    for caps in braces.captures_iter(text) {
        let found = caps.get(0).unwrap();
        let group = caps.get(1).and_then(|m| m.as_str().parse().ok()).unwrap_or(0);
        let inner = &caps[2];
        let (answer, hint) = inner.split_once("::").unwrap_or((inner, ""));
        if !answer.trim().is_empty() {
            candidates.push(ClozeToken { start: found.start(), end: found.end(), index: group,
                answer: answer.to_owned(), hint: (!hint.trim().is_empty()).then(|| hint.trim().to_owned()) });
        }
    }
    for caps in highlights.captures_iter(text) {
        let found = caps.get(0).unwrap();
        let answer = caps[1].trim();
        if !answer.is_empty() {
            candidates.push(ClozeToken { start: found.start(), end: found.end(), index: 0,
                answer: answer.to_owned(), hint: None });
        }
    }
    for caps in spans.captures_iter(text) {
        let is_cloze = classes.captures(&caps[1])
            .and_then(|attr| attr.get(1).or_else(|| attr.get(2)).map(|m| m.as_str()))
            .is_some_and(|value| value.split_ascii_whitespace().any(|class| class.eq_ignore_ascii_case("cloze")));
        let answer = caps[2].trim();
        if is_cloze && !answer.is_empty() {
            let found = caps.get(0).unwrap();
            candidates.push(ClozeToken { start: found.start(), end: found.end(), index: 0,
                answer: answer.to_owned(), hint: None });
        }
    }
    candidates.sort_by_key(|t| (t.start, std::cmp::Reverse(t.end)));
    let mut end = 0;
    candidates.retain(|t| {
        if t.start < end { return false; }
        end = t.end;
        true
    });
    let mut used: BTreeSet<_> = candidates.iter().map(|t| t.index).filter(|i| *i > 0).collect();
    let mut next = 1;
    for token in candidates.iter_mut().filter(|t| t.index == 0) {
        while used.contains(&next) { next += 1; }
        token.index = next;
        used.insert(next);
        next += 1;
    }
    candidates
}

pub fn has_cloze_markup(text: &str) -> bool {
    !parse_cloze_tokens(text).is_empty()
}

pub fn normalize_cloze_markup(text: &str) -> String {
    let mut output = String::new();
    let mut cursor = 0;
    for token in parse_cloze_tokens(text) {
        output.push_str(&text[cursor..token.start]);
        output.push_str(&format!("{{{{c{}::{}", token.index, token.answer));
        if let Some(hint) = token.hint {
            output.push_str("::");
            output.push_str(&hint);
        }
        output.push_str("}}");
        cursor = token.end;
    }
    output.push_str(&text[cursor..]);
    output
}

/// Progressive reveal follows the native keyboard order (group number, then occurrence).
pub fn render_cloze_html(text: &str, revealed_count: usize) -> String {
    let tokens = parse_cloze_tokens(text);
    let mut order: Vec<_> = tokens.iter().map(|t| (t.index, t.start)).collect();
    order.sort_unstable();
    let revealed: BTreeSet<_> = order.into_iter().take(revealed_count).map(|(_, start)| start).collect();
    let mut out = String::new();
    let mut cursor = 0;
    for token in tokens {
        out.push_str(&escape_html(&text[cursor..token.start]));
        if revealed.contains(&token.start) {
            out.push_str("<span class=\"cloze-revealed\">");
            out.push_str(&escape_html(&token.answer));
            out.push_str("</span>");
        } else {
            out.push_str("<span class=\"cloze-hidden\">[");
            out.push_str(&escape_html(token.hint.as_deref().unwrap_or("…")));
            out.push_str("]</span>");
        }
        cursor = token.end;
    }
    out.push_str(&escape_html(&text[cursor..]));
    out
}

pub(crate) fn escape_html(s: &str) -> String {
    s.replace('&', "&amp;").replace('<', "&lt;").replace('>', "&gt;").replace('"', "&quot;")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_cloze_with_hint() {
        let s = "艾宾浩斯遗忘曲线与 Bjork「{{c1::合意困难::Desirable Difficulties}}」";
        let tokens = parse_cloze_tokens(s);
        assert_eq!(tokens.len(), 1);
        assert_eq!(tokens[0].answer, "合意困难");
        assert_eq!(tokens[0].hint.as_deref(), Some("Desirable Difficulties"));
    }
}
