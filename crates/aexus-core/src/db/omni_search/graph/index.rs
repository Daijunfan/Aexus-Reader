use super::GraphNode;
use std::collections::{HashMap, HashSet};

// Native Omni walks at most five parent links; empty titles still consume a level.
const MAX_ANCESTORS: usize = 5;

pub(super) type Index = HashMap<String, Option<usize>>;

pub(super) fn key(id: &str) -> String {
    uuid::Uuid::parse_str(id).map(|id| id.to_string()).unwrap_or_else(|_| id.to_owned())
}

pub(super) fn insert(index: &mut Index, id: &str, position: usize) {
    index.entry(key(id)).and_modify(|previous| {
        if *previous != Some(position) { *previous = None; }
    }).or_insert(Some(position));
}

pub(super) fn find(index: &Index, id: &str) -> Option<usize> {
    index.get(&key(id)).copied().flatten()
}

pub(super) fn ancestor_titles(
    nodes: &[GraphNode],
    parents: &[Option<String>],
    aliases: &Index,
    start: usize,
) -> Vec<String> {
    let mut result = Vec::new();
    let mut visited = HashSet::from([start]);
    let mut parent = parents.get(start).and_then(Option::as_deref);
    for _ in 0..MAX_ANCESTORS {
        let Some(position) = parent.and_then(|id| find(aliases, id)) else { break; };
        if !visited.insert(position) { break; }
        let Some(node) = nodes.get(position) else { break; };
        if !node.title.is_empty() { result.push(node.title.clone()); }
        parent = parents.get(position).and_then(Option::as_deref);
    }
    result.reverse();
    result
}
