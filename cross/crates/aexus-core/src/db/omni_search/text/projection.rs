//! Display-only port of native ClozeMarkupProjection's balanced scanner.
use std::borrow::Cow;
use std::ops::Range;

struct Header {
    content: usize,
    valid_index: bool,
}

fn header(bytes: &[u8], start: usize) -> Option<Header> {
    let tail = bytes.get(start..)?;
    if !tail.starts_with(b"{{c") && !tail.starts_with(b"{{C") {
        return None;
    }
    let mut cursor = start + 3;
    let digits = cursor;
    let mut index = Some(0_i64);
    while let Some(digit) = bytes.get(cursor).filter(|byte| byte.is_ascii_digit()) {
        index = index.and_then(|n| n.checked_mul(10)?.checked_add(i64::from(*digit - b'0')));
        cursor += 1;
    }
    if cursor == digits || !bytes.get(cursor..)?.starts_with(b"::") {
        return None;
    }
    // An overflowing number still marks an outer/nested token boundary.
    Some(Header { content: cursor + 2, valid_index: index.is_some() })
}

fn scan(bytes: &[u8], opening: Header) -> (usize, Option<Range<usize>>) {
    let start = opening.content;
    let mut cursor = start;
    let mut depth = 0usize;
    let mut answer_end = None;
    let mut nested = false;
    while cursor < bytes.len() {
        if bytes[cursor] == b'\\' {
            cursor += 2.min(bytes.len() - cursor);
            continue;
        }
        let tail = &bytes[cursor..];
        if depth == 0 {
            if tail.starts_with(b"}}") {
                let end = answer_end.unwrap_or(cursor);
                let answer = (!nested && opening.valid_index && end > start).then_some(start..end);
                return (cursor + 2, answer);
            }
            if answer_end.is_none() && tail.starts_with(b"::") {
                answer_end = Some(cursor);
                cursor += 2;
                continue;
            }
        }
        if let Some(inner) = header(bytes, cursor) {
            nested = true;
            depth = depth.saturating_add(2);
            cursor = inner.content;
            continue;
        }
        if bytes[cursor] == b'{' {
            depth = depth.saturating_add(1);
        } else if bytes[cursor] == b'}' && depth > 0 {
            depth -= 1;
        }
        cursor += 1;
    }
    (bytes.len(), None)
}

pub(in crate::db::omni_search) fn plain(raw: &str) -> Cow<'_, str> {
    if !raw.contains("{{") {
        return Cow::Borrowed(raw);
    }
    let bytes = raw.as_bytes();
    let mut output = String::new();
    let mut cursor = 0;
    let mut retained = 0;
    while cursor < bytes.len() {
        if bytes[cursor] == b'\\' {
            cursor += 2.min(bytes.len() - cursor);
            continue;
        }
        if let Some(opening) = header(bytes, cursor) {
            let (end, answer) = scan(bytes, opening);
            if let Some(answer) = answer {
                // Delimiters are ASCII, hence all ranges are UTF-8 boundaries.
                output.push_str(&raw[retained..cursor]);
                output.push_str(&raw[answer]);
                retained = end;
            }
            cursor = end;
        } else {
            cursor += 1;
        }
    }
    if retained == 0 {
        Cow::Borrowed(raw)
    } else {
        output.push_str(&raw[retained..]);
        Cow::Owned(output)
    }
}
