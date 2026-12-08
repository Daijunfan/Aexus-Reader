use regex::Regex;
use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ClozeToken {
    pub index: usize,
    pub start: usize,
    pub end: usize,
    pub answer: String,
    pub hint: Option<String>,
}

/// Parses progressive cloze syntax `{{c1::answer}}` or `{{c2::answer::hint}}` (case-insensitive `c`/`C`).
pub fn parse_cloze_tokens(text: &str) -> Vec<ClozeToken> {
    let re = Regex::new(r"\{\{[cC](\d+)::([^{}:]+?)(?:::([^{}]+?))?\}\}").unwrap();
    re.captures_iter(text)
        .filter_map(|cap| {
            let full = cap.get(0)?;
            let index = cap.get(1)?.as_str().parse::<usize>().ok().unwrap_or(1);
            let answer = cap.get(2)?.as_str().to_string();
            let hint = cap.get(3).map(|m| m.as_str().to_string());
            Some(ClozeToken {
                index,
                start: full.start(),
                end: full.end(),
                answer,
                hint,
            })
        })
        .collect()
}

pub fn has_cloze_markup(text: &str) -> bool {
    text.contains("{{c") || text.contains("{{C")
}

/// Renders cloze text into HTML spans where items with `ordinal < revealed_count` are shown.
pub fn render_cloze_html(text: &str, revealed_count: usize) -> String {
    let tokens = parse_cloze_tokens(text);
    if tokens.is_empty() {
        return escape_html(text);
    }
    let mut out = String::new();
    let mut cursor = 0usize;
    for (i, tok) in tokens.iter().enumerate() {
        if tok.start > cursor {
            out.push_str(&escape_html(&text[cursor..tok.start]));
        }
        if i < revealed_count {
            out.push_str("<span class=\"cloze-revealed\">");
            out.push_str(&escape_html(&tok.answer));
            out.push_str("</span>");
        } else {
            let placeholder = tok.hint.as_deref().unwrap_or("...");
            out.push_str("<span class=\"cloze-hidden\">[");
            out.push_str(&escape_html(placeholder));
            out.push_str("]</span>");
        }
        cursor = tok.end;
    }
    if cursor < text.len() {
        out.push_str(&escape_html(&text[cursor..]));
    }
    out
}

fn escape_html(s: &str) -> String {
    s.replace('&', "&amp;")
        .replace('<', "&lt;")
        .replace('>', "&gt;")
        .replace('"', "&quot;")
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
