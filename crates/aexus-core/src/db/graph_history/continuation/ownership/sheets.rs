use super::at;
use crate::db::graph_history::continuation::{conflict, invalid, model};
use anyhow::Result;
use serde_json::Value;
use std::collections::BTreeSet;

fn owner(sheet: &Value) -> Result<Option<&str>> {
    match at(sheet, &["extras", "aexus.margin.childMapID"]) {
        None | Some(Value::Null) => Ok(None),
        Some(Value::String(id)) => Ok(Some(id)),
        _ => Err(invalid("子画布原生归属必须为标识或空值")),
    }
}

/// A previously existing sheet cannot become another native owner's sheet during
/// continuation. New sheets still use the ordinary creation/import path.
pub(super) fn validate(study: &str, source: &Value, submitted: &Value, current: &Value) -> Result<()> {
    let source = model::collection(source, "sheets")?;
    let submitted = model::collection(submitted, "sheets")?;
    let current = model::collection(current, "sheets")?;
    let ids: BTreeSet<_> = source.keys().chain(submitted.keys()).chain(current.keys()).collect();
    for id in ids {
        let before = source.get(id).map(owner).transpose()?;
        let next = submitted.get(id).map(owner).transpose()?;
        let now = current.get(id).map(owner).transpose()?;
        if before.zip(now).is_some_and(|(before, now)| before != now)
            || before.or(now).zip(next).is_some_and(|(before, next)| before != next)
        {
            return Err(conflict(study));
        }
    }
    Ok(())
}
