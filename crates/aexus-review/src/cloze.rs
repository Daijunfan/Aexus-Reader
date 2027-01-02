use serde::{Deserialize, Serialize};
use std::collections::BTreeSet;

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

const SCOPE_NAMESPACES: &[&str] = &[
    "std", "alloc", "crate", "Self", "fmt", "io", "fs", "mem", "ptr", "sync", "ops", "iter",
    "env", "cv", "Eigen", "tokio", "serde", "chrono", "regex", "anyhow", "rusqlite", "tauri",
    "Vec", "HashMap", "BTreeMap", "HashSet", "BTreeSet", "Rc", "RefCell", "Mutex", "PathBuf",
    "Uuid",
];

const CSS_PSEUDO_ELEMENTS: &[&str] = &[
    "before", "after", "first-line", "first-letter", "selection", "placeholder", "marker",
    "backdrop", "part", "slotted",
];

fn is_ascii_ident_byte(b: u8) -> bool {
    b.is_ascii_alphanumeric() || b == b'_'
}

fn is_ascii_ident(s: &str) -> bool {
    let bytes = s.as_bytes();
    !bytes.is_empty()
        && (bytes[0].is_ascii_alphabetic() || bytes[0] == b'_')
        && bytes.iter().all(|&b| is_ascii_ident_byte(b))
}

fn find_fenced_code_end(text: &str, line_start: usize) -> Option<usize> {
    let bytes = text.as_bytes();
    let len = bytes.len();
    let mut i = line_start;
    let mut spaces = 0;
    while i < len && bytes[i] == b' ' && spaces < 3 {
        i += 1;
        spaces += 1;
    }
    if i >= len || (bytes[i] != b'`' && bytes[i] != b'~') {
        return None;
    }
    let fence_char = bytes[i];
    let fence_start = i;
    while i < len && bytes[i] == fence_char {
        i += 1;
    }
    let fence_len = i - fence_start;
    if fence_len < 3 {
        return None;
    }
    // CommonMark: backtick fence info string cannot contain backticks.
    let mut line_end = i;
    while line_end < len && bytes[line_end] != b'\n' {
        if fence_char == b'`' && bytes[line_end] == b'`' {
            return None;
        }
        line_end += 1;
    }
    let mut cursor = if line_end < len { line_end + 1 } else { len };
    while cursor < len {
        let mut j = cursor;
        let mut lead = 0;
        while j < len && bytes[j] == b' ' && lead < 3 {
            j += 1;
            lead += 1;
        }
        let close_start = j;
        while j < len && bytes[j] == fence_char {
            j += 1;
        }
        let close_len = j - close_start;
        if close_len >= fence_len {
            while j < len && matches!(bytes[j], b' ' | b'\t' | b'\r') {
                j += 1;
            }
            if j == len || bytes[j] == b'\n' {
                return Some(if j < len { j + 1 } else { len });
            }
        }
        while cursor < len && bytes[cursor] != b'\n' {
            cursor += 1;
        }
        if cursor < len {
            cursor += 1;
        }
    }
    Some(len)
}

fn find_inline_code_end(text: &str, pos: usize) -> Option<usize> {
    let bytes = text.as_bytes();
    let len = bytes.len();
    let mut tick_len = 0;
    while pos + tick_len < len && bytes[pos + tick_len] == b'`' {
        tick_len += 1;
    }
    if tick_len == 0 {
        return None;
    }
    let mut j = pos + tick_len;
    while j < len {
        if bytes[j] == b'`' {
            let run_start = j;
            while j < len && bytes[j] == b'`' {
                j += 1;
            }
            if j - run_start == tick_len {
                return Some(j);
            }
        } else {
            j += 1;
        }
    }
    None
}

fn is_scope_segment(seg: &str) -> bool {
    if let Some(lt) = seg.find('<') {
        seg.ends_with('>') && is_ascii_ident(&seg[..lt])
    } else {
        is_ascii_ident(seg)
    }
}

fn is_scope_path(left: &str) -> bool {
    if left.is_empty() || left.chars().any(char::is_whitespace) {
        return false;
    }
    let trimmed = left.strip_prefix("::").unwrap_or(left);
    !trimmed.is_empty() && trimmed.split("::").all(is_scope_segment)
}

fn is_cjk_or_fullwidth(c: char) -> bool {
    matches!(
        c as u32,
        0x3000..=0x303F
            | 0x3400..=0x4DBF
            | 0x4E00..=0x9FFF
            | 0xF900..=0xFAFF
            | 0xFF00..=0xFFEF
    )
}

fn is_currency_after_number(text: &str, start: usize) -> bool {
    let bytes = text.as_bytes();
    if start >= bytes.len() || !bytes[start].is_ascii_digit() {
        return false;
    }
    let mut k = start;
    while k < bytes.len() {
        if bytes[k].is_ascii_digit() {
            k += 1;
        } else if matches!(bytes[k], b'.' | b',')
            && bytes.get(k + 1).is_some_and(u8::is_ascii_digit)
        {
            k += 2;
        } else {
            break;
        }
    }
    let Some(next) = text[k..].chars().next() else {
        return true;
    };
    if is_cjk_or_fullwidth(next) {
        return true;
    }
    if matches!(next, ':' | ';' | '?' | ')' | ']' | '}' | '"' | '\'') {
        return true;
    }
    if matches!(next, ',' | '.') {
        let rest = text[k + next.len_utf8()..].trim_start_matches(' ');
        return !rest
            .chars()
            .next()
            .is_some_and(|c| c.is_ascii_digit() || c == '\\');
    }
    if matches!(next, ' ' | '\t') {
        let rest = text[k + next.len_utf8()..].trim_start_matches([' ', '\t']);
        let mut chars = rest.chars();
        let Some(first) = chars.next() else {
            return true;
        };
        if is_cjk_or_fullwidth(first) {
            return true;
        }
        if first.is_ascii_alphabetic()
            && chars.next().is_some_and(|c| c.is_ascii_alphabetic())
        {
            return true;
        }
    }
    false
}

/// Finds the byte index of the closing `$$` for a display math block starting at `start` (after the opening `$$`).
pub(crate) fn find_double_dollar_end(text: &str, start: usize) -> Option<usize> {
    let bytes = text.as_bytes();
    let len = bytes.len();
    let mut i = start;
    while i + 1 < len {
        if bytes[i] == b'\\' {
            i += 1;
            if i < len {
                let ch_len = text[i..].chars().next().map_or(1, char::len_utf8);
                i += ch_len;
            }
            continue;
        }
        if bytes[i] == b'$' && bytes[i + 1] == b'$' {
            return Some(i);
        }
        let ch_len = text[i..].chars().next().map_or(1, char::len_utf8);
        i += ch_len;
    }
    None
}

/// Finds the byte index of the closing `$` for an inline math span starting at `start` (after the opening `$`),
/// rejecting currency amounts like `$10 to $20`, `$5，`, or `$10::price`.
pub(crate) fn find_single_dollar_end(text: &str, start: usize) -> Option<usize> {
    let bytes = text.as_bytes();
    let len = bytes.len();
    if start >= len || bytes[start] == b'$' {
        return None;
    }
    let first = text[start..].chars().next()?;
    if first.is_whitespace() || is_currency_after_number(text, start) {
        return None;
    }
    let mut i = start;
    while i < len {
        let b = bytes[i];
        if b == b'\n' || b == b'\r' {
            return None;
        }
        if b == b'\\' {
            i += 1;
            if i < len {
                let ch_len = text[i..].chars().next().map_or(1, char::len_utf8);
                i += ch_len;
            }
            continue;
        }
        if b == b'$' {
            if i > start {
                let prev = text[start..i].chars().next_back()?;
                let next_is_digit = bytes.get(i + 1).is_some_and(u8::is_ascii_digit);
                if !prev.is_whitespace() && !next_is_digit {
                    return Some(i);
                }
            }
            return None;
        }
        let ch_len = text[i..].chars().next().map_or(1, char::len_utf8);
        i += ch_len;
    }
    None
}

fn is_scope_separator(left: &str, right: &str) -> bool {
    if !is_scope_path(left) || right.is_empty() {
        return false;
    }
    let rb = right.as_bytes()[0];
    if !is_ascii_ident_byte(rb) {
        return false;
    }
    if !right.chars().any(char::is_whitespace) {
        if (rb.is_ascii_alphabetic() || rb == b'_')
            && (right.contains('(')
                || right.contains(')')
                || right.contains('<')
                || right.contains('>')
                || right.contains('[')
                || right.contains(']')
                || right.contains(';')
                || right.contains("->")
                || right.contains("::"))
        {
            return true;
        }
        if CSS_PSEUDO_ELEMENTS.contains(&right) {
            return true;
        }
    }
    if is_ascii_ident(right) {
        let left_seg = left.rsplit("::").next().unwrap_or(left);
        if SCOPE_NAMESPACES.contains(&left_seg) || left.contains("::") {
            return true;
        }
    }
    false
}

fn split_cloze_answer_and_hint(inner: &str) -> (&str, Option<String>) {
    let bytes = inner.as_bytes();
    let len = bytes.len();
    let mut positions = Vec::new();
    let mut i = 0;
    let mut brace_depth = 0usize;
    while i < len {
        let b = bytes[i];
        if b == b'\\' {
            i += 1;
            if i < len {
                let ch_len = inner[i..].chars().next().map_or(1, char::len_utf8);
                i += ch_len;
            }
            continue;
        }
        if b == b'`' {
            if let Some(end) = find_inline_code_end(inner, i) {
                i = end;
                continue;
            }
        }
        if b == b'$' {
            if i + 1 < len && bytes[i + 1] == b'$' {
                if let Some(end) = find_double_dollar_end(inner, i + 2) {
                    if !inner[i + 2..end].trim().is_empty() {
                        i = end + 2;
                        continue;
                    }
                }
                i += 2;
                continue;
            }
            if let Some(end) = find_single_dollar_end(inner, i + 1) {
                i = end + 1;
                continue;
            }
            i += 1;
            continue;
        }
        if b == b'{' {
            brace_depth += 1;
            i += 1;
            continue;
        }
        if b == b'}' {
            brace_depth = brace_depth.saturating_sub(1);
            i += 1;
            continue;
        }
        if brace_depth == 0 && b == b':' && i + 1 < len && bytes[i + 1] == b':' {
            positions.push(i);
            i += 2;
            continue;
        }
        let ch_len = inner[i..].chars().next().map_or(1, char::len_utf8);
        i += ch_len;
    }
    let Some(&pos) = positions.last() else {
        return (inner, None);
    };
    let left = &inner[..pos];
    let right = &inner[pos + 2..];
    if is_scope_separator(left, right) {
        return (inner, None);
    }
    let trimmed = right.trim();
    (left, (!trimmed.is_empty()).then(|| trimmed.to_owned()))
}

fn try_parse_braced_cloze(text: &str, pos: usize) -> Option<(usize, Option<ClozeToken>)> {
    let bytes = text.as_bytes();
    let len = bytes.len();
    if pos + 6 > len || bytes[pos] != b'{' || bytes[pos + 1] != b'{' {
        return None;
    }
    if !matches!(bytes[pos + 2], b'c' | b'C') {
        return None;
    }
    let num_start = pos + 3;
    if num_start >= len || !(b'1'..=b'9').contains(&bytes[num_start]) {
        return None;
    }
    let mut num_end = num_start + 1;
    while num_end < len && num_end - num_start < 3 && bytes[num_end].is_ascii_digit() {
        num_end += 1;
    }
    if num_end + 1 >= len || bytes[num_end] != b':' || bytes[num_end + 1] != b':' {
        return None;
    }
    let group: usize = text[num_start..num_end].parse().ok()?;
    let content_start = num_end + 2;
    let mut j = content_start;
    let mut brace_depth = 0usize;
    while j < len {
        let b = bytes[j];
        if b == b'\\' {
            j += 1;
            if j < len {
                let ch_len = text[j..].chars().next().map_or(1, char::len_utf8);
                j += ch_len;
            }
            continue;
        }
        if b == b'`' {
            if let Some(end) = find_inline_code_end(text, j) {
                j = end;
                continue;
            }
        }
        if b == b'{' {
            brace_depth += 1;
            j += 1;
            continue;
        }
        if b == b'}' {
            if brace_depth > 0 {
                brace_depth -= 1;
                j += 1;
                continue;
            }
            if j + 1 < len && bytes[j + 1] == b'}' {
                let inner = &text[content_start..j];
                let (answer, hint) = split_cloze_answer_and_hint(inner);
                let token = (!answer.trim().is_empty()).then(|| ClozeToken {
                    index: group,
                    start: pos,
                    end: j + 2,
                    answer: answer.to_owned(),
                    hint,
                });
                return Some((j + 2, token));
            }
            j += 1;
            continue;
        }
        let ch_len = text[j..].chars().next().map_or(1, char::len_utf8);
        j += ch_len;
    }
    None
}

fn try_parse_highlight_cloze(text: &str, pos: usize) -> Option<(usize, ClozeToken)> {
    let bytes = text.as_bytes();
    let len = bytes.len();
    if pos + 4 > len || bytes[pos] != b'=' || bytes[pos + 1] != b'=' {
        return None;
    }
    if pos > 0 && bytes[pos - 1] == b'=' {
        return None;
    }
    if pos + 2 < len && bytes[pos + 2] == b'=' {
        return None;
    }
    let content_start = pos + 2;
    let first_ch = text[content_start..].chars().next()?;
    if first_ch.is_whitespace() {
        return None;
    }
    if pos > 0 {
        let before = bytes[pos - 1];
        if matches!(before, b')' | b']')
            || (is_ascii_ident_byte(before)
                && (is_ascii_ident_byte(bytes[content_start])
                    || matches!(bytes[content_start], b'(' | b'[')))
        {
            return None;
        }
    }
    let mut j = content_start;
    while j < len {
        let b = bytes[j];
        if b == b'\n' || b == b'\r' {
            return None;
        }
        if b == b'=' && j + 1 < len && bytes[j + 1] == b'=' {
            if j + 2 < len && bytes[j + 2] == b'=' {
                return None;
            }
            let content = &text[content_start..j];
            let last_ch = content.chars().next_back()?;
            if last_ch.is_whitespace() {
                return None;
            }
            let after_pos = j + 2;
            if after_pos < len {
                let after = bytes[after_pos];
                if matches!(after, b'(' | b'[')
                    || ((is_ascii_ident_byte(bytes[j - 1]) || matches!(bytes[j - 1], b')' | b']'))
                        && is_ascii_ident_byte(after))
                {
                    return None;
                }
            }
            if (content.contains("&&") || content.contains("||"))
                && ((pos > 0 && (is_ascii_ident_byte(bytes[pos - 1]) || matches!(bytes[pos - 1], b')' | b']')))
                    || (after_pos < len
                        && (is_ascii_ident_byte(bytes[after_pos]) || matches!(bytes[after_pos], b'(' | b'[' | b'!' | b'-'))))
            {
                return None;
            }
            let answer = content.trim();
            if answer.is_empty() {
                return None;
            }
            return Some((
                after_pos,
                ClozeToken {
                    index: 0,
                    start: pos,
                    end: after_pos,
                    answer: answer.to_owned(),
                    hint: None,
                },
            ));
        }
        let ch_len = text[j..].chars().next().map_or(1, char::len_utf8);
        j += ch_len;
    }
    None
}

fn has_cloze_class(attrs: &str) -> bool {
    let bytes = attrs.as_bytes();
    let len = bytes.len();
    let mut i = 0;
    while i + 5 <= len {
        let word_start = i == 0 || !is_ascii_ident_byte(bytes[i - 1]);
        if word_start
            && attrs[i..i + 5].eq_ignore_ascii_case("class")
            && (i + 5 == len || !is_ascii_ident_byte(bytes[i + 5]))
        {
            let mut j = i + 5;
            while j < len && bytes[j].is_ascii_whitespace() {
                j += 1;
            }
            if j < len && bytes[j] == b'=' {
                j += 1;
                while j < len && bytes[j].is_ascii_whitespace() {
                    j += 1;
                }
                if j < len && matches!(bytes[j], b'"' | b'\'') {
                    let quote = bytes[j];
                    let val_start = j + 1;
                    if let Some(rel_end) = attrs[val_start..].find(char::from(quote)) {
                        let val = &attrs[val_start..val_start + rel_end];
                        if val
                            .split_ascii_whitespace()
                            .any(|c| c.eq_ignore_ascii_case("cloze"))
                        {
                            return true;
                        }
                        i = val_start + rel_end + 1;
                        continue;
                    }
                }
            }
        }
        i += 1;
    }
    false
}

fn try_parse_span_cloze(text: &str, pos: usize) -> Option<(usize, ClozeToken)> {
    let bytes = text.as_bytes();
    let len = bytes.len();
    if pos + 6 > len || !text[pos..pos + 5].eq_ignore_ascii_case("<span") {
        return None;
    }
    if !(bytes[pos + 5].is_ascii_whitespace() || bytes[pos + 5] == b'>') {
        return None;
    }
    let open_end = pos + 5 + text[pos + 5..].find('>')?;
    let attrs = &text[pos + 5..open_end];
    if !has_cloze_class(attrs) {
        return None;
    }
    let body_start = open_end + 1;
    let close_lt = body_start + text[body_start..].find('<')?;
    let body = &text[body_start..close_lt];
    if body.contains('>') {
        return None;
    }
    if close_lt + 7 > len || !text[close_lt..close_lt + 6].eq_ignore_ascii_case("</span") {
        return None;
    }
    let mut j = close_lt + 6;
    while j < len && bytes[j].is_ascii_whitespace() {
        j += 1;
    }
    if j >= len || bytes[j] != b'>' {
        return None;
    }
    let answer = body.trim();
    if answer.is_empty() {
        return None;
    }
    let end = j + 1;
    Some((
        end,
        ClozeToken {
            index: 0,
            start: pos,
            end,
            answer: answer.to_owned(),
            hint: None,
        },
    ))
}

fn scan_code_region_for_explicit_clozes(text: &str, start: usize, end: usize, out: &mut Vec<ClozeToken>) {
    let bytes = text.as_bytes();
    let mut i = start;
    while i < end {
        if bytes[i] == b'{' && i + 1 < end && bytes[i + 1] == b'{' {
            if let Some((tok_end, token)) = try_parse_braced_cloze(&text[..end], i) {
                if let Some(tok) = token {
                    out.push(tok);
                }
                i = tok_end;
                continue;
            }
            i += 2;
            continue;
        }
        let ch_len = text[i..end].chars().next().map_or(1, char::len_utf8);
        i += ch_len;
    }
}

pub fn parse_cloze_tokens(text: &str) -> Vec<ClozeToken> {
    let bytes = text.as_bytes();
    let len = bytes.len();
    let mut candidates = Vec::new();
    let mut i = 0;
    let mut at_line_start = true;
    while i < len {
        if at_line_start {
            if let Some(end) = find_fenced_code_end(text, i) {
                scan_code_region_for_explicit_clozes(text, i, end, &mut candidates);
                i = end;
                at_line_start = true;
                continue;
            }
        }
        let b = bytes[i];
        if b == b'\n' {
            i += 1;
            at_line_start = true;
            continue;
        }
        at_line_start = false;
        if b == b'`' {
            if let Some(end) = find_inline_code_end(text, i) {
                scan_code_region_for_explicit_clozes(text, i, end, &mut candidates);
                i = end;
                continue;
            }
            while i < len && bytes[i] == b'`' {
                i += 1;
            }
            continue;
        }
        if b == b'{' && i + 1 < len && bytes[i + 1] == b'{' {
            if let Some((end, token)) = try_parse_braced_cloze(text, i) {
                if let Some(tok) = token {
                    candidates.push(tok);
                }
                at_line_start = end > 0 && bytes[end - 1] == b'\n';
                i = end;
                continue;
            }
            i += 2;
            continue;
        }
        if b == b'=' && i + 1 < len && bytes[i + 1] == b'=' {
            if let Some((end, tok)) = try_parse_highlight_cloze(text, i) {
                candidates.push(tok);
                i = end;
                continue;
            }
            while i < len && bytes[i] == b'=' {
                i += 1;
            }
            continue;
        }
        if b == b'<' {
            if let Some((end, tok)) = try_parse_span_cloze(text, i) {
                candidates.push(tok);
                i = end;
                continue;
            }
        }
        let ch_len = text[i..].chars().next().map_or(1, char::len_utf8);
        i += ch_len;
    }

    let mut used: BTreeSet<_> = candidates
        .iter()
        .map(|t| t.index)
        .filter(|i| *i > 0)
        .collect();
    let mut next = 1;
    for token in candidates.iter_mut().filter(|t| t.index == 0) {
        while used.contains(&next) {
            next += 1;
        }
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
    let revealed: BTreeSet<_> = order
        .into_iter()
        .take(revealed_count)
        .map(|(_, start)| start)
        .collect();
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

    #[test]
    fn parses_nested_latex_braces_in_cloze() {
        let s = r"公式 {{c1::$\frac{a}{b}$::分数}} 和 {{c2::$x^{2}$}} 以及 {{c3::\text{ok}}}";
        let tokens = parse_cloze_tokens(s);
        assert_eq!(tokens.len(), 3);
        assert_eq!(tokens[0].index, 1);
        assert_eq!(tokens[0].answer, r"$\frac{a}{b}$");
        assert_eq!(tokens[0].hint.as_deref(), Some("分数"));
        assert_eq!(tokens[1].index, 2);
        assert_eq!(tokens[1].answer, r"$x^{2}$");
        assert_eq!(tokens[1].hint, None);
        assert_eq!(tokens[2].index, 3);
        assert_eq!(tokens[2].answer, r"\text{ok}");
        assert_eq!(tokens[2].hint, None);
    }

    #[test]
    fn ignores_code_equality_template_vars_and_scope_operators() {
        assert!(parse_cloze_tokens("if (a == b && c == d) return;").is_empty());
        assert!(parse_cloze_tokens("if (a==b && c==d) return;").is_empty());
        assert!(parse_cloze_tokens("template {{var}} and {{x + y}}").is_empty());
        assert!(parse_cloze_tokens("```\nif (a == b && c == d)\n==hi==\n{{var}}\n```").is_empty());
        assert!(parse_cloze_tokens("inline `==hi==` and `{{var}}`").is_empty());

        let code_cloze = parse_cloze_tokens("`{{c1::foo}}` and\n```ts\nconst y = {{c2::bar}};\n```");
        assert_eq!(code_cloze.len(), 2);
        assert_eq!(code_cloze[0].answer, "foo");
        assert_eq!(code_cloze[1].answer, "bar");

        let scope = parse_cloze_tokens("Use {{c1::std::vector}} and {{c2::std::vector<int>}}");
        assert_eq!(scope.len(), 2);
        assert_eq!(scope[0].answer, "std::vector");
        assert_eq!(scope[0].hint, None);
        assert_eq!(scope[1].answer, "std::vector<int>");
        assert_eq!(scope[1].hint, None);

        let scope_hint = parse_cloze_tokens("Use {{c1::std::vector::动态数组}} and {{c2::Good::hintA}}");
        assert_eq!(scope_hint.len(), 2);
        assert_eq!(scope_hint[0].answer, "std::vector");
        assert_eq!(scope_hint[0].hint.as_deref(), Some("动态数组"));
        assert_eq!(scope_hint[1].answer, "Good");
        assert_eq!(scope_hint[1].hint.as_deref(), Some("hintA"));

        let hl = parse_cloze_tokens("这是==重点==内容 and ==key term==.");
        assert_eq!(hl.len(), 2);
        assert_eq!(hl[0].answer, "重点");
        assert_eq!(hl[1].answer, "key term");
    }

    #[test]
    fn preserves_english_underscore_currency_hints_and_ignores_call_equality() {
        let cases = [
            ("{{c1::real time::latency}}", "real time", Some("latency")),
            ("{{c1::neural net::AI}}", "neural net", Some("AI")),
            ("{{c1::TCP_SYN::handshake}}", "TCP_SYN", Some("handshake")),
            ("{{c1::synapse::nerve_gap}}", "synapse", Some("nerve_gap")),
            ("{{c1::Cost is $10::price}}", "Cost is $10", Some("price")),
            ("{{c1::Result::outcome}}", "Result", Some("outcome")),
            ("{{c1::Option::choice}}", "Option", Some("choice")),
            ("{{c1::File::doc}}", "File", Some("doc")),
            ("{{c1::Box::container}}", "Box", Some("container")),
            ("{{c1::time::unit}}", "time", Some("unit")),
            ("{{c1::self::identity}}", "self", Some("identity")),
            ("{{c1::path::route}}", "path", Some("route")),
        ];
        for (input, answer, hint) in cases {
            let tokens = parse_cloze_tokens(input);
            assert_eq!(tokens.len(), 1, "input: {input}");
            assert_eq!(tokens[0].answer, answer, "input: {input}");
            assert_eq!(tokens[0].hint.as_deref(), hint, "input: {input}");
        }

        assert!(parse_cloze_tokens("if (f()==1 && g()==2) return;").is_empty());
        assert!(parse_cloze_tokens("if (a[0]==1 && b[0]==2) return;").is_empty());
        assert!(parse_cloze_tokens("if (a==(1) && b==(2)) return;").is_empty());
        assert!(parse_cloze_tokens("if (f()==1 || g()==2) return;").is_empty());

        let prose_bool = parse_cloze_tokens("记住 ==a && b== 的含义");
        assert_eq!(prose_bool.len(), 1);
        assert_eq!(prose_bool[0].answer, "a && b");
    }
}
