use anyhow::{ensure, Context, Result};
use serde_json::Value;
use std::collections::HashSet;
use uuid::Uuid;

// Match TopicClipboard.rootTopics for every native insertion format: preserve
// independent-root order, keep the first duplicate root, and let an ancestor
// own its selected descendants even when the descendant occurs first.
pub(super) fn normalize(topics: &mut Vec<Value>) -> Result<()> {
    if topics.len() <= 1 {
        return Ok(());
    }
    let root_ids: HashSet<_> = topics.iter().map(id).collect::<Result<_>>()?;
    let mut nested_roots = HashSet::new();
    let mut visited = HashSet::new();
    let mut pending = Vec::new();
    for topic in topics.iter() {
        pending.extend(children(topic)?);
    }
    while let Some(topic) = pending.pop() {
        let topic_id = id(topic)?;
        if !visited.insert(topic_id) {
            continue;
        }
        if root_ids.contains(&topic_id) {
            nested_roots.insert(topic_id);
        }
        pending.extend(children(topic)?);
    }
    let mut included = HashSet::new();
    let mut roots = Vec::with_capacity(topics.len());
    for topic in std::mem::take(topics) {
        let topic_id = id(&topic)?;
        if !nested_roots.contains(&topic_id) && included.insert(topic_id) {
            roots.push(topic);
        }
    }
    ensure!(!roots.is_empty(), "clipboard contains no independent roots");
    *topics = roots;
    Ok(())
}

fn id(topic: &Value) -> Result<Uuid> {
    Uuid::parse_str(topic.get("id").and_then(Value::as_str).context("topic requires an ID")?)
        .context("invalid topic UUID")
}

fn children(topic: &Value) -> Result<&[Value]> {
    topic.get("children").and_then(Value::as_array).map(Vec::as_slice)
        .context("topic children must be an array")
}
