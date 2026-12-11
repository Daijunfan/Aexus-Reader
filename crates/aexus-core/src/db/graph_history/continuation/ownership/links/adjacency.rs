use super::{at, node_id, DETAILS};
use crate::db::graph_history::continuation::{invalid, model};
use anyhow::Result;
use serde_json::Value;
use std::collections::BTreeSet;

fn neighbors(topic: &Value) -> Result<BTreeSet<&str>> {
    let Some(value) = at(topic, &["extras", DETAILS, "linkedNodeIDs"]) else { return Ok(BTreeSet::new()); };
    Ok(model::strings(value)?.into_iter().collect())
}

/// Caller-maintained back-references are evidence for a real relationship intent,
/// never an independent whole-array replacement of the current native neighbors.
pub(super) fn validate(
    source: &Value,
    submitted: &Value,
    affected: &BTreeSet<(String, String)>,
    final_pairs: &BTreeSet<(String, String)>,
) -> Result<()> {
    let before = model::collection(source, "topics")?;
    for (id, next) in model::collection(submitted, "topics")? {
        let Some(old) = before.get(id) else { continue; };
        let old_raw = at(old, &["extras", DETAILS, "linkedNodeIDs"]);
        let next_raw = at(next, &["extras", DETAILS, "linkedNodeIDs"]);
        if old_raw == next_raw { continue; }
        let old = neighbors(old)?;
        let next_ids = neighbors(next)?;
        let own = node_id(next)?;
        for peer in old.symmetric_difference(&next_ids) {
            let pair = if own < *peer { (own.to_owned(), (*peer).to_owned()) }
                else { ((*peer).to_owned(), own.to_owned()) };
            if !affected.contains(&pair) || final_pairs.contains(&pair) != next_ids.contains(peer) {
                return Err(invalid("原生邻接变化缺少对应的关系编辑"));
            }
        }
    }
    Ok(())
}
