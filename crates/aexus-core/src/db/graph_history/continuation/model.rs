use super::invalid;
use aexus_mind::Workbook;
use anyhow::Result;
use serde_json::{json, Map, Value};

mod tree;
mod validation;

pub(super) const KINDS: [&str; 5] = ["sheets", "topics", "relationships", "boundaries", "summaries"];

pub(super) fn object(value: &Value) -> Result<&Map<String, Value>> {
    value.as_object().ok_or_else(|| invalid("工作簿实体必须为对象"))
}

pub(super) fn collection<'a>(model: &'a Value, name: &str) -> Result<&'a Map<String, Value>> {
    model.get(name).and_then(Value::as_object).ok_or_else(|| invalid("缺少工作簿实体集合"))
}

pub(super) fn collection_mut<'a>(model: &'a mut Value, name: &str) -> Result<&'a mut Map<String, Value>> {
    model.get_mut(name).and_then(Value::as_object_mut).ok_or_else(|| invalid("缺少工作簿实体集合"))
}

pub(super) fn strings(value: &Value) -> Result<Vec<&str>> {
    value.as_array().ok_or_else(|| invalid("工作簿结构引用必须为数组"))?
        .iter().map(|value| value.as_str().ok_or_else(|| invalid("工作簿结构引用必须为标识"))).collect()
}

fn identifier(value: &Value) -> Result<&str> {
    value.get("id").and_then(Value::as_str).filter(|id| !id.trim().is_empty())
        .ok_or_else(|| invalid("工作簿实体缺少稳定标识"))
}

fn take_list(value: &mut Value, name: &str) -> Result<Vec<Value>> {
    let list = value.as_object_mut().and_then(|value| value.remove(name))
        .ok_or_else(|| invalid("缺少工作簿模型集合"))?;
    match list {
        Value::Array(list) => Ok(list),
        _ => Err(invalid("工作簿模型集合必须为数组")),
    }
}

fn insert(model: &mut Value, kind: &str, value: Value) -> Result<String> {
    let id = identifier(&value)?.to_owned();
    if collection_mut(model, kind)?.insert(id.clone(), value).is_some() {
        return Err(invalid("工作簿包含重复的规范标识"));
    }
    Ok(id)
}

fn topic(model: &mut Value, mut value: Value) -> Result<String> {
    let children = take_list(&mut value, "children")?.into_iter()
        .map(|child| topic(model, child)).collect::<Result<Vec<_>>>()?;
    value["children"] = json!(children);
    insert(model, "topics", value)
}

/// Canonical IDs, not foreign aliases, separate entity properties from forest topology.
/// No unknown array is inspected or flattened.
pub(super) fn flatten(book: &Workbook) -> Result<Value> {
    validation::typed(book)?;
    let mut properties = serde_json::to_value(book)?;
    let sheets = take_list(&mut properties, "sheets")?;
    let mut model = json!({
        "properties":properties, "sheetOrder":[],
        "sheets":{}, "topics":{}, "relationships":{}, "boundaries":{}, "summaries":{}
    });
    let mut order = Vec::new();
    for mut sheet in sheets {
        let root = sheet.as_object_mut().and_then(|sheet| sheet.remove("root"))
            .ok_or_else(|| invalid("工作表缺少根节点"))?;
        sheet["root"] = json!(topic(&mut model, root)?);
        let floating = take_list(&mut sheet, "floating")?.into_iter()
            .map(|node| topic(&mut model, node)).collect::<Result<Vec<_>>>()?;
        sheet["floating"] = json!(floating);
        for kind in ["relationships", "boundaries", "summaries"] {
            let ids = take_list(&mut sheet, kind)?.into_iter()
                .map(|value| insert(&mut model, kind, value)).collect::<Result<Vec<_>>>()?;
            sheet[kind] = json!(ids);
        }
        order.push(insert(&mut model, "sheets", sheet)?);
    }
    model["sheetOrder"] = json!(order);
    tree::validate(&model)?;
    Ok(model)
}

pub(super) fn rebuild(model: Value) -> Result<Workbook> {
    tree::rebuild(model)
}
