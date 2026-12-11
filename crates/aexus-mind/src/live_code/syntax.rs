//! Shared quoting and Mermaid shape tokens used by parsing and reconciliation.

use crate::model::Topic;

pub(super) fn json_string(s: &str) -> String {
    serde_json::Value::String(s.to_owned()).to_string()
}

pub(super) fn unquote(s: &str) -> String {
    serde_json::from_str::<String>(s).unwrap_or_else(|_| s.to_owned())
}

pub(super) fn mermaid_shape(topic: &Topic) -> String {
    let title = &topic.title;
    let safe = if title.is_empty() || title.trim() != title || title.contains(['(', ')', '[', ']', '{', '}', '"', '\\', '\n'])
        || title.starts_with("%%") || title.contains('\r') { json_string(title) } else { title.to_owned() };
    match topic.style.shape.as_str() {
        "ellipse" | "circle" => format!("(({safe}))"),
        "cloud" => format!(")){safe}(("),
        "hexagon" => format!("{{{{{safe}}}}}"),
        "rectangle" => format!("[{safe}]"),
        _ => format!("({safe})"),
    }
}

pub(super) fn parse_mermaid_node_text(raw: &str) -> (String, String) {
    let first = raw.find(['(', '[', '{', ')']);
    let s = first.filter(|&at| raw[..at].chars().all(|c| c.is_ascii_alphanumeric() || matches!(c, '_' | '-')))
        .map_or(raw, |at| &raw[at..]);
    for (left, right, shape) in [
        ("((", "))", "ellipse"), ("{{", "}}", "hexagon"), ("))", "((", "cloud"),
        (")", "(", "cloud"), ("[", "]", "rectangle"), ("(", ")", "rounded"),
    ] {
        if let Some(inner) = s.strip_prefix(left).and_then(|t| t.strip_suffix(right)) {
            return (unquote(inner.trim()), shape.to_owned());
        }
    }
    (unquote(raw), "rounded".to_owned())
}
