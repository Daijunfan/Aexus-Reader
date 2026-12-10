use super::{collection, collection_mut, identifier, invalid, object, strings, KINDS};
use aexus_mind::Workbook;
use anyhow::Result;
use serde_json::{json, Value};
use std::collections::{HashMap, HashSet};

fn visit<'a>(
    model: &'a Value,
    id: &'a str,
    global: &mut HashSet<&'a str>,
    local: &mut HashSet<&'a str>,
) -> Result<()> {
    if !global.insert(id) { return Err(invalid("节点不能重复、成环或拥有多个父节点")); }
    let node = collection(model, "topics")?.get(id).ok_or_else(|| invalid("节点引用不存在"))?;
    local.insert(id);
    for child in strings(&node["children"])? { visit(model, child, global, local)?; }
    Ok(())
}

fn aliases<'a>(nodes: impl Iterator<Item = (&'a String, &'a Value)>) -> Result<()> {
    let entries: Vec<_> = nodes.collect();
    let mut canonical = HashMap::new();
    for (id, _) in &entries {
        if canonical.insert(id.to_ascii_lowercase(), id.as_str()).is_some() {
            return Err(invalid("规范标识的大小写存在歧义"));
        }
    }
    for (id, value) in entries {
        if let Some(alias) = value.get("foreignID").and_then(Value::as_str) {
            if canonical.get(&alias.to_ascii_lowercase()).is_some_and(|target| *target != id.as_str()) {
                return Err(invalid("外部标识不能遮蔽另一个实体的规范标识"));
            }
        }
    }
    Ok(())
}

pub(super) fn validate(model: &Value) -> Result<()> {
    for kind in KINDS {
        for (key, value) in collection(model, kind)? {
            if identifier(value)? != key { return Err(invalid("工作簿实体标识与集合不一致")); }
        }
    }
    let order = strings(&model["sheetOrder"])?;
    if order.is_empty() { return Err(invalid("工作簿至少包含一张工作表")); }
    aliases(collection(model, "sheets")?.iter())?;
    let mut sheets = HashSet::new();
    let mut topics = HashSet::new();
    let mut annotations: HashMap<&str, HashSet<&str>> = HashMap::new();
    for id in order {
        if !sheets.insert(id) { return Err(invalid("工作表顺序包含重复标识")); }
        let sheet = collection(model, "sheets")?.get(id).ok_or_else(|| invalid("工作表引用不存在"))?;
        let root = sheet["root"].as_str().ok_or_else(|| invalid("工作表缺少根节点"))?;
        let mut local = HashSet::new();
        visit(model, root, &mut topics, &mut local)?;
        for id in strings(&sheet["floating"])? { visit(model, id, &mut topics, &mut local)?; }
        aliases(collection(model, "topics")?.iter().filter(|(id, _)| local.contains(id.as_str())))?;
        for kind in ["relationships", "boundaries", "summaries"] {
            let used = annotations.entry(kind).or_default();
            for id in strings(&sheet[kind])? {
                if !used.insert(id) { return Err(invalid("同一注解不能属于多张工作表")); }
                let value = collection(model, kind)?.get(id).ok_or_else(|| invalid("注解引用不存在"))?;
                let references = if kind == "relationships" {
                    let source = value["source"].as_str().ok_or_else(|| invalid("关系缺少源节点"))?;
                    let target = value["target"].as_str().ok_or_else(|| invalid("关系缺少目标节点"))?;
                    vec![source, target]
                } else { strings(&value["topics"])? };
                if references.iter().any(|id| !local.contains(id)) {
                    return Err(invalid("注解引用必须在所属工作表中"));
                }
            }
        }
    }
    if sheets.len() != collection(model, "sheets")?.len()
        || topics.len() != collection(model, "topics")?.len()
    {
        return Err(invalid("工作簿包含不可达实体"));
    }
    for kind in ["relationships", "boundaries", "summaries"] {
        if annotations.get(kind).map_or(0, HashSet::len) != collection(model, kind)?.len() {
            return Err(invalid("工作簿包含不可达注解"));
        }
    }
    Ok(())
}

fn take(model: &mut Value, kind: &str, id: &str) -> Result<Value> {
    collection_mut(model, kind)?.remove(id).ok_or_else(|| invalid("工作簿实体重复或不存在"))
}

fn node(model: &mut Value, id: &str) -> Result<Value> {
    let mut value = take(model, "topics", id)?;
    let children = strings(&value["children"])?.into_iter().map(str::to_owned).collect::<Vec<_>>();
    value["children"] = Value::Array(children.iter().map(|id| node(model, id)).collect::<Result<_>>()?);
    Ok(value)
}

pub(super) fn rebuild(mut model: Value) -> Result<Workbook> {
    validate(&model)?;
    let order = strings(&model["sheetOrder"])?.into_iter().map(str::to_owned).collect::<Vec<_>>();
    let mut sheets = Vec::new();
    for id in order {
        let mut sheet = take(&mut model, "sheets", &id)?;
        let root = sheet["root"].as_str().ok_or_else(|| invalid("工作表缺少根节点"))?.to_owned();
        sheet["root"] = node(&mut model, &root)?;
        let floating = strings(&sheet["floating"])?.into_iter().map(str::to_owned).collect::<Vec<_>>();
        sheet["floating"] = Value::Array(floating.iter().map(|id| node(&mut model, id)).collect::<Result<_>>()?);
        for kind in ["relationships", "boundaries", "summaries"] {
            let ids = strings(&sheet[kind])?.into_iter().map(str::to_owned).collect::<Vec<_>>();
            sheet[kind] = Value::Array(ids.iter().map(|id| take(&mut model, kind, id)).collect::<Result<_>>()?);
        }
        sheets.push(sheet);
    }
    let mut properties = object(&model["properties"])?.clone();
    properties.insert("sheets".into(), json!(sheets));
    let book: Workbook = serde_json::from_value(Value::Object(properties))?;
    super::validation::typed(&book)?;
    Ok(book)
}
