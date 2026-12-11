//! Native Mermaid node delimiters, quoted titles, and marker names.

pub(super) fn directive_title(value: &str) -> String {
    let value = value.trim();
    value.strip_prefix('"').and_then(|text| text.strip_suffix('"'))
        .or_else(|| value.strip_prefix('\'').and_then(|text| text.strip_suffix('\'')))
        .unwrap_or(value).to_owned()
}

fn whole_quoted(text: &str) -> bool {
    let Some(quote) = text.chars().next().filter(|quote| matches!(*quote, '"' | '\'')) else { return false };
    let mut escaping = false;
    for (at, character) in text.char_indices().skip(1) {
        if escaping { escaping = false; }
        else if character == '\\' { escaping = true; }
        else if character == quote { return at + character.len_utf8() == text.len(); }
    }
    false
}

fn unquote(text: &str) -> String {
    if !whole_quoted(text) { return text.to_owned(); }
    let Some(quote) = text.chars().next() else { return text.to_owned() };
    let mut out = String::with_capacity(text.len());
    let mut escaping = false;
    for character in text[1..text.len() - 1].chars() {
        if escaping {
            if character != quote && character != '\\' { out.push('\\'); }
            out.push(character);
            escaping = false;
        } else if character == '\\' { escaping = true; }
        else { out.push(character); }
    }
    if escaping { out.push('\\'); }
    out
}

fn spans_cleanly(inner: &str, open: &str, close: &str) -> bool {
    if whole_quoted(inner) { return true; }
    if open.starts_with(')') { return !inner.contains(close); }
    let (Some(open), Some(close)) = (open.chars().next(), close.chars().next()) else { return true };
    let mut depth = 0usize;
    let mut quote = None;
    let mut escaping = false;
    for character in inner.chars() {
        if escaping { escaping = false; continue; }
        if character == '\\' && quote.is_some() { escaping = true; continue; }
        if let Some(active) = quote {
            if character == active { quote = None; }
            continue;
        }
        if matches!(character, '"' | '\'') { quote = Some(character); continue; }
        if character == open { depth += 1; }
        else if character == close {
            if depth == 0 { return false; }
            depth -= 1;
        }
    }
    depth == 0
}

pub(super) fn marker(value: &str) -> Option<&'static str> {
    let value = value.to_ascii_lowercase();
    if value.contains("star") { Some("star-yellow") }
    else if value.contains("flag") { Some("flag-red") }
    else if value.contains("check") || value.contains("done") { Some("task-done") }
    else if ["fire", "bolt", "exclamation"].iter().any(|name| value.contains(*name)) { Some("priority-1") }
    else if value.contains("heart") || value.contains("smile") { Some("smiley-smile") }
    else if ["book", "lightbulb", "idea"].iter().any(|name| value.contains(*name)) { Some("symbol-idea") }
    else { None }
}

pub(super) fn node(raw: &str) -> (String, String, Vec<String>) {
    let mut text = raw.trim();
    let mut markers = Vec::new();
    if !whole_quoted(text) && text.ends_with(')') {
        if let Some((title, suffix)) = text.split_once("::icon(") {
            if let Some(specification) = suffix.strip_suffix(')') {
                if let Some(value) = marker(specification) { markers.push(value.to_owned()); }
                text = title.trim();
            }
        }
    }
    if whole_quoted(text) { return (unquote(text), "rounded".into(), markers); }
    for (open, close, shape) in [
        ("(((", ")))", "ellipse"), ("((", "))", "ellipse"),
        ("))", "((", "cloud"), (")", "(", "cloud"), ("{{", "}}", "hexagon"),
        ("(", ")", "rounded"), ("[", "]", "rectangle"),
    ] {
        if let Some(at) = text.find(open) {
            let prefix = &text[..at];
            if !prefix.chars().all(|character| character.is_alphanumeric() || matches!(character, '_' | '-')) {
                continue;
            }
            if let Some(inner) = text.get(at + open.len()..).and_then(|tail| tail.strip_suffix(close)) {
                let inner = inner.trim();
                if spans_cleanly(inner, open, close) { return (unquote(inner), shape.into(), markers); }
            }
        }
    }
    (unquote(text), "rounded".into(), markers)
}
