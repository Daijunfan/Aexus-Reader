//! ATX headings share the native reader's fence/math/indentation semantics.

use super::heuristic::{source_lines, tree_from_flat};
use crate::models::TocItem;

fn trim_spaces(text: &str) -> &str {
    text.trim_matches([' ', '\t'])
}

pub(super) fn headings(content: &str) -> Vec<TocItem> {
    let mut flat = Vec::new();
    let mut fence: Option<(u8, usize)> = None;
    let mut in_math = false;
    for (line_index, raw) in source_lines(content).enumerate() {
        let line = if line_index == 0 { raw.strip_prefix('\u{feff}').unwrap_or(raw) } else { raw };
        let indentation = line.bytes().take_while(|byte| *byte == b' ').count();
        let candidate = &line[indentation..];
        if let Some((marker, length)) = fence {
            let count = candidate.bytes().take_while(|byte| *byte == marker).count();
            if indentation <= 3 && count >= length && trim_spaces(&candidate[count..]).is_empty() {
                fence = None;
            }
            continue;
        }
        if line.trim() == "$$" {
            in_math = !in_math;
            continue;
        }
        if in_math || indentation > 3 {
            continue;
        }
        if let Some(marker @ (b'`' | b'~')) = candidate.as_bytes().first().copied() {
            let count = candidate.bytes().take_while(|byte| *byte == marker).count();
            if count >= 3 && (marker == b'~' || !candidate[count..].contains('`')) {
                fence = Some((marker, count));
                continue;
            }
        }
        let hashes = candidate.bytes().take_while(|byte| *byte == b'#').count();
        if !(1..=6).contains(&hashes) {
            continue;
        }
        let remainder = &candidate[hashes..];
        if !remainder.is_empty() && !remainder.starts_with([' ', '\t']) {
            continue;
        }
        let mut title = trim_spaces(remainder);
        let closing = title.bytes().rev().take_while(|byte| *byte == b'#').count();
        if closing > 0 {
            let before = &title[..title.len() - closing];
            if before.is_empty() || before.ends_with([' ', '\t']) {
                title = trim_spaces(before);
            }
        }
        if !title.is_empty() {
            flat.push(TocItem {
                id: String::new(), title: title.to_owned(), page_index: 0,
                level: hashes as i32 - 1, anchor: None, children: Vec::new(),
            });
        }
    }
    tree_from_flat(flat)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn atx_matches_native_fences_math_and_closing_hashes() {
        let input = "\u{feff}# Root ###\n\n```rust\n# code\n```\n$$\n# math\n$$\n  ### Child ##\n    # indented\n\t# tabbed\n#missing-space\n## Keep #suffix\n";
        let items = headings(input);
        assert_eq!(items.len(), 1);
        assert_eq!(items[0].title, "Root");
        assert_eq!(items[0].children.iter().map(|item| item.title.as_str()).collect::<Vec<_>>(),
            ["Child", "Keep #suffix"]);
        assert!(items[0].children.iter().all(|item| item.page_index == 0));
    }
}
