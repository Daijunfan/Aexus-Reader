use super::graph::{identity, validate_identity};
use super::ClipboardError;
use crate::model::Topic;
use anyhow::Result;
use std::collections::HashSet;

/// Legacy payloads may repeat a selected descendant before its selected ancestor.
pub(super) fn normalized_roots(topics: &[Topic]) -> Result<Vec<Topic>> {
    let root_ids: HashSet<_> = topics.iter().map(|topic| identity(&topic.id)).collect();
    let mut nested_roots = HashSet::new();
    for root in topics {
        let mut seen = HashSet::new();
        let mut pending = vec![(root, true)];
        while let Some((topic, is_root)) = pending.pop() {
            validate_identity("topic", &topic.id)?;
            let key = identity(&topic.id);
            if !seen.insert(key.clone()) {
                return Err(ClipboardError::DuplicateIdentity {
                    kind: "topic", id: topic.id.clone(),
                }.into());
            }
            if !is_root && root_ids.contains(&key) {
                nested_roots.insert(key);
            }
            pending.extend(topic.children.iter().rev().map(|child| (child, false)));
        }
    }
    let mut included = HashSet::new();
    let roots: Vec<_> = topics.iter().filter(|topic| {
        let key = identity(&topic.id);
        !nested_roots.contains(&key) && included.insert(key)
    }).cloned().collect();
    if roots.is_empty() {
        return Err(ClipboardError::EmptySelection.into());
    }
    Ok(roots)
}

pub(super) fn clear_positions(topics: &mut [Topic]) {
    let mut pending: Vec<_> = topics.iter_mut().collect();
    while let Some(topic) = pending.pop() {
        topic.position = None;
        pending.extend(topic.children.iter_mut());
    }
}

pub(super) fn outline_text(topics: &[Topic]) -> String {
    let mut lines = Vec::new();
    let mut pending: Vec<_> = topics.iter().rev().map(|topic| (topic, 0usize)).collect();
    while let Some((topic, depth)) = pending.pop() {
        let title: String = topic.title.chars().map(|character| {
            if matches!(character, '\n' | '\r' | '\t' | '\u{000b}' | '\u{000c}'
                | '\u{0085}' | '\u{2028}' | '\u{2029}')
            {
                ' '
            } else {
                character
            }
        }).collect();
        lines.push(format!("{}{title}", "\t".repeat(depth)));
        pending.extend(topic.children.iter().rev().map(|child| (child, depth + 1)));
    }
    lines.join("\n")
}
