//! Legacy Mermaid flowchart projection used by native smart paste.
//! The native subtree API returns only the first sheet root. Relationship edges
//! register their endpoints, but sheet annotations are outside that return type.

use crate::model::Topic;
use std::collections::{HashMap, HashSet};

#[derive(Default)]
struct Bucket {
    title: Option<String>,
    order: Vec<String>,
    labels: HashMap<String, String>,
    edges: Vec<(String, String)>,
}

impl Bucket {
    fn register(&mut self, id: String, label: Option<String>) {
        if !self.labels.contains_key(&id) {
            self.order.push(id.clone());
            self.labels.insert(id.clone(), label.unwrap_or(id));
        } else if let Some(label) = label {
            self.labels.insert(id, label);
        }
    }
}

pub(super) fn is_header(line: &str) -> bool {
    let lower = line.to_ascii_lowercase();
    lower == "flowchart" || lower.starts_with("flowchart ")
        || lower == "graph" || lower.starts_with("graph ")
}

pub(super) fn parse(lines: &[&str]) -> Vec<Topic> {
    let mut buckets = Vec::new();
    let mut active = Bucket::default();
    let mut inside_subgraph = false;
    let mut title = None;
    for raw in lines {
        let line = raw.trim();
        if line.is_empty() { continue; }
        if let Some(comment) = line.strip_prefix("%%") {
            if let Some((key, value)) = comment.split_once(':') {
                if key.trim().eq_ignore_ascii_case("title") {
                    let value = value.trim();
                    let value = value.strip_prefix('"').and_then(|text| text.strip_suffix('"'))
                        .or_else(|| value.strip_prefix('\'').and_then(|text| text.strip_suffix('\'')))
                        .unwrap_or(value).to_owned();
                    if !value.is_empty() { title = Some(value); }
                }
            }
            continue;
        }
        let lower = line.to_ascii_lowercase();
        // Direction and other sheet directives do not change the returned topic.
        if lower.starts_with("flowchart") || lower.starts_with("graph") { continue; }
        if lower.starts_with("subgraph ") {
            if !active.order.is_empty() { buckets.push(std::mem::take(&mut active)); }
            let rest = line["subgraph ".len()..].trim();
            let (_, label) = node_token(rest);
            active = Bucket {
                title: label.or_else(|| (!rest.is_empty()).then(|| rest.to_owned())),
                ..Bucket::default()
            };
            inside_subgraph = true;
            continue;
        }
        if lower == "end" && inside_subgraph {
            buckets.push(std::mem::take(&mut active));
            inside_subgraph = false;
            continue;
        }
        if let Some((left, right)) = line.split_once("-.->") {
            let mut right = right.trim();
            if let Some(after) = right.strip_prefix('|') {
                if let Some((_, rest)) = after.split_once('|') { right = rest.trim(); }
            }
            let (left_id, left_label) = node_token(left);
            let (right_id, right_label) = node_token(right);
            if !left_id.is_empty() && !right_id.is_empty() {
                active.register(left_id, left_label);
                active.register(right_id, right_label);
            }
            continue;
        }
        if let Some((left, right)) = line.split_once("-->") {
            let (left_id, left_label) = node_token(left);
            let (right_id, right_label) = node_token(right);
            if !left_id.is_empty() && !right_id.is_empty() {
                active.register(left_id.clone(), left_label);
                active.register(right_id.clone(), right_label);
                active.edges.push((left_id, right_id));
            }
            continue;
        }
        let (id, label) = node_token(line);
        if !id.is_empty() && label.is_some() { active.register(id, label); }
    }
    if !active.order.is_empty() { buckets.push(active); }
    let Some(first) = buckets.into_iter().next() else {
        return vec![Topic::new(title.unwrap_or_else(|| "Central Topic".into()))];
    };
    let mut roots = build_roots(&first);
    if roots.len() == 1 {
        if let Some(root) = roots.pop() { return vec![root]; }
    }
    let title = first.title.or(title)
        .or_else(|| roots.first().map(|root| root.title.clone()))
        .unwrap_or_else(|| "Sheet 1".into());
    vec![Topic::with_children(title, roots)]
}

fn node_token(raw: &str) -> (String, Option<String>) {
    let token = raw.trim();
    for (open, close) in [
        ("[\"", "\"]"), ("((\"", "\"))"), ("(\"", "\")"),
        ("[", "]"), ("((", "))"), ("(", ")"),
    ] {
        if let Some(at) = token.find(open) {
            if let Some(body) = token.get(at + open.len()..).and_then(|tail| tail.strip_suffix(close)) {
                let id = token[..at].trim();
                if !id.is_empty() { return (id.to_owned(), Some(decode_label(body))); }
            }
        }
    }
    (token.to_owned(), None)
}

fn decode_label(label: &str) -> String {
    let mut text = label.replace("<br/>", "\n").replace("<br>", "\n");
    for (encoded, decoded) in [
        ("#quot;", "\""), ("#124;", "|"), ("#93;", "]"), ("#92;", "\\"),
        ("#91;", "["), ("#62;", ">"), ("#60;", "<"), ("#38;", "&"), ("#35;", "#"),
    ] {
        text = text.replace(encoded, decoded);
    }
    text
}

fn build_roots(bucket: &Bucket) -> Vec<Topic> {
    let mut children: HashMap<&str, Vec<&str>> = HashMap::new();
    let mut has_parent = HashSet::new();
    for (parent, child) in &bucket.edges {
        children.entry(parent).or_default().push(child);
        has_parent.insert(child.as_str());
    }
    let mut root_ids: Vec<_> = bucket.order.iter().map(String::as_str)
        .filter(|id| !has_parent.contains(id)).collect();
    if root_ids.is_empty() {
        root_ids.extend(bucket.order.first().map(String::as_str));
    }
    let mut visited = HashSet::new();
    let mut roots = Vec::new();
    for root in root_ids {
        visited.insert(root);
        let topic = Topic::new(bucket.labels.get(root).map_or(root, String::as_str));
        let mut stack = vec![(topic, children.get(root).cloned().unwrap_or_default().into_iter())];
        while !stack.is_empty() {
            let next = stack.last_mut().and_then(|(_, children)| {
                children.find(|child| !visited.contains(*child))
            });
            if let Some(child) = next {
                visited.insert(child);
                let topic = Topic::new(bucket.labels.get(child).map_or(child, String::as_str));
                stack.push((topic, children.get(child).cloned().unwrap_or_default().into_iter()));
            } else if let Some((topic, _)) = stack.pop() {
                if let Some((parent, _)) = stack.last_mut() { parent.children.push(topic); }
                else { roots.push(topic); }
            }
        }
    }
    roots
}
