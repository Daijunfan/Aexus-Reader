use super::*;

#[derive(Clone, Copy)]
pub(super) enum ClozeText {
    Plain,
    Mask,
    Isolate(usize),
}

pub(super) fn cloze_text(text: &str, mode: ClozeText) -> String {
    let mut result = String::new();
    let mut cursor = 0;
    for t in parse_cloze_tokens(text) {
        result.push_str(&text[cursor..t.start]);
        match mode {
            ClozeText::Mask => result.push_str(&format!("[{}]", t.hint.as_deref().unwrap_or("…"))),
            ClozeText::Isolate(group) if group == t.index => {
                result.push_str("{{c1::");
                result.push_str(&t.answer);
                if let Some(hint) = t.hint {
                    result.push_str("::");
                    result.push_str(&hint);
                }
                result.push_str("}}");
            }
            _ => result.push_str(&t.answer),
        }
        cursor = t.end;
    }
    result.push_str(&text[cursor..]);
    result
}

pub(super) fn shorten(text: &str, limit: usize) -> String {
    if text.chars().count() <= limit {
        return text.to_owned();
    }
    let mut short: String = text.chars().take(limit).collect();
    short.push('…');
    short
}

pub(super) fn headline(text: &str) -> String {
    let line = text.lines().next().unwrap_or("").trim();
    if line.is_empty() {
        "原书摘录卡".into()
    } else if line.chars().count() > 120 {
        shorten(line, 118)
    } else {
        line.into()
    }
}

pub(super) fn smart_cloze(text: &str) -> String {
    let text = text.trim();
    for (open, close) in [('「', '」'), ('“', '”'), ('《', '》')] {
        for (i, _) in text.match_indices(open) {
            let start = i + open.len_utf8();
            if let Some((term, _)) = text[start..].split_once(close) {
                if (2..=28).contains(&term.chars().count()) {
                    return format!(
                        "{}{{{{c1::{term}}}}}{}",
                        &text[..start],
                        &text[start + term.len()..]
                    );
                }
            }
        }
    }
    for sep in ["：", ": ", "是指", "定义为", "核心是", " — ", " is "] {
        if let Some((before, after)) = text.split_once(sep) {
            let rhs = after.trim();
            if (2..=60).contains(&rhs.chars().count()) {
                return format!("{before}{sep}{{{{c1::{rhs}}}}}");
            }
        }
    }
    let mut start = 0;
    let mut clauses = Vec::new();
    for (i, c) in text.char_indices() {
        let decimal = c == '.'
            && i > 0
            && text.as_bytes()[i - 1].is_ascii_digit()
            && text.as_bytes().get(i + 1).is_some_and(u8::is_ascii_digit);
        if matches!(c, '，' | ',' | '；' | ';' | '。' | '\n' | '.') && !decimal {
            let clause = text[start..i].trim();
            if !clause.is_empty() {
                clauses.push(clause);
            }
            start = i + c.len_utf8();
        }
    }
    if !text[start..].trim().is_empty() {
        clauses.push(text[start..].trim());
    }
    if let Some(&term) = clauses.get(1).filter(|t| t.chars().count() >= 3) {
        let i = term.as_ptr() as usize - text.as_ptr() as usize;
        return format!(
            "{}{{{{c1::{term}}}}}{}",
            &text[..i],
            &text[i + term.len()..]
        );
    }
    text.to_owned()
}

pub(super) fn merged_lines<'a>(parts: impl IntoIterator<Item = &'a str>) -> String {
    let mut seen = HashMap::<String, usize>::new();
    let mut values = Vec::new();
    for s in parts {
        let s = s.trim();
        if s.is_empty() {
            continue;
        }
        let key = cloze_text(s, ClozeText::Plain);
        if let Some(&i) = seen.get(&key) {
            if has_cloze_markup(s) && !has_cloze_markup(values[i]) {
                values[i] = s;
            }
        } else {
            seen.insert(key, values.len());
            values.push(s);
        }
    }
    values.join("\n\n")
}

pub(super) struct Question {
    pub(super) mode: Mode,
    pub(super) title: String,
    pub(super) prompt: String,
    pub(super) back: String,
    pub(super) cloze: String,
}
impl Question {
    pub(super) fn plain(mode: Mode, title: String, prompt: &str, back: &str) -> Self {
        Self {
            mode,
            title,
            prompt: prompt.into(),
            back: back.into(),
            cloze: String::new(),
        }
    }
    pub(super) fn cloze(title: String, markup: &str, back: String) -> Self {
        let cloze = normalize_cloze_markup(markup);
        Self {
            mode: Mode::Cloze,
            title,
            prompt: cloze_text(&cloze, ClozeText::Mask),
            back,
            cloze,
        }
    }
}

pub(in crate::db) fn format_child_outline(child_titles: &[String]) -> Option<String> {
    const MAX_ITEMS: usize = 12;
    let items: Vec<&str> = child_titles
        .iter()
        .map(|s| s.trim())
        .filter(|s| !s.is_empty())
        .collect();
    if items.is_empty() {
        return None;
    }
    let mut lines: Vec<String> = items
        .iter()
        .take(MAX_ITEMS)
        .map(|title| format!("• {title}"))
        .collect();
    if items.len() > MAX_ITEMS {
        lines.push(format!("… 共 {} 项", items.len()));
    }
    Some(lines.join("\n"))
}

pub(in crate::db) const EMPTY_HEADING_BACK_HINT: &str =
    "（暂未填写卡片正文，请回忆该主题要点或在导图中补充笔记）";

pub(in crate::db) fn non_spoiler_recall_prompt(text: &str) -> String {
    let trimmed = text.trim();
    if trimmed.is_empty() {
        return "请辨识并回忆此截图摘录的核心内容".into();
    }
    let auto = smart_cloze(trimmed);
    if has_cloze_markup(&auto) {
        let masked = cloze_text(&auto, ClozeText::Mask);
        if masked.trim() != trimmed {
            return masked;
        }
    }
    let chars: Vec<char> = trimmed.chars().collect();
    if chars.len() >= 8 {
        let mut cut = (chars.len() * 2) / 5;
        cut = cut.clamp(4, 48.min(chars.len().saturating_sub(3)));
        if chars.get(cut).is_some_and(|c| c.is_ascii_alphanumeric()) {
            if let Some(space) = (cut..chars.len().saturating_sub(2))
                .take(10)
                .find(|&i| chars[i].is_whitespace())
            {
                cut = space;
            } else if let Some(space) = (3..cut)
                .rev()
                .take(10)
                .find(|&i| chars[i].is_whitespace())
            {
                cut = space;
            }
        }
        let prefix: String = chars[..cut].iter().collect();
        let prefix = prefix.trim_end();
        if !prefix.is_empty() && prefix != trimmed {
            return format!("{prefix} ……（请回忆完整摘录）");
        }
    }
    "请回忆摘录完整内容".into()
}

pub(super) fn node_question(
    title: &str,
    body: &str,
    comments: &[&str],
    child_titles: &[String],
    has_image: bool,
    mode: Mode,
) -> Question {
    let comment = comments.join("\n");
    let combined = [title, body, &comment]
        .into_iter()
        .filter(|s| !s.is_empty())
        .collect::<Vec<_>>()
        .join("\n");
    if has_cloze_markup(&combined) {
        let simple_title = cloze_text(title, ClozeText::Plain);
        let simple_body = cloze_text(body, ClozeText::Plain);
        let redundant = !simple_title.is_empty()
            && simple_body
                .trim_start()
                .starts_with(simple_title.trim_end_matches('…'));
        let markup = if !redundant && has_cloze_markup(title) && has_cloze_markup(body) {
            format!("{title}\n{body}")
        } else if has_cloze_markup(body) {
            body.into()
        } else if redundant && has_cloze_markup(title) {
            title.into()
        } else {
            combined
        };
        let plain = cloze_text(&markup, ClozeText::Plain);
        let back = merged_lines(std::iter::once(plain.as_str()).chain(comments.iter().copied()));
        return Question::cloze(
            if title.is_empty() {
                "挖空记忆卡".into()
            } else {
                cloze_text(title, ClozeText::Mask)
            },
            &markup,
            back,
        );
    }
    if !comments.is_empty()
        && (!body.is_empty() || !title.is_empty())
        && mode == Mode::ExcerptToComment
    {
        return Question::plain(
            mode,
            if title.is_empty() {
                "摘录批注卡".into()
            } else {
                title.into()
            },
            if body.is_empty() { title } else { body },
            &merged_lines(comments.iter().copied()),
        );
    }
    if !title.is_empty() && (!body.is_empty() || !comments.is_empty()) && title != body {
        return Question::plain(
            if mode == Mode::FrontBack {
                mode
            } else {
                Mode::TitleToContent
            },
            title.into(),
            title,
            &merged_lines(std::iter::once(body).chain(comments.iter().copied())),
        );
    }
    if !title.is_empty() && body.is_empty() && comments.is_empty() {
        if let Some(outline) = format_child_outline(child_titles) {
            return Question::plain(
                if mode == Mode::FrontBack {
                    mode
                } else {
                    Mode::TitleToContent
                },
                title.into(),
                title,
                &outline,
            );
        }
    }
    let text = if body.is_empty() { title } else { body };
    if mode != Mode::FrontBack && text.chars().count() > 14 {
        let auto = smart_cloze(text);
        if has_cloze_markup(&auto) {
            return Question::cloze(
                if title.is_empty() {
                    "重点回忆卡".into()
                } else {
                    shorten(title, 36)
                },
                &auto,
                text.into(),
            );
        }
    }
    let mut prompt = if text.is_empty() {
        "请辨识并回忆此截图摘录的核心内容".into()
    } else {
        shorten(text, 240)
    };
    let back = if !comments.is_empty() {
        comments.join("\n\n")
    } else if text.is_empty() {
        "参见原书截图".into()
    } else if body.is_empty() && !has_image {
        EMPTY_HEADING_BACK_HINT.into()
    } else {
        text.into()
    };
    if !text.is_empty() && prompt.trim() == back.trim() {
        prompt = non_spoiler_recall_prompt(text);
    }
    Question::plain(
        Mode::FrontBack,
        if text.is_empty() {
            "图文闪卡".into()
        } else {
            shorten(text, 32)
        },
        &prompt,
        &back,
    )
}
