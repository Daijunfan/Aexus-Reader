use super::modern::decode_sheet;
use crate::model::Workbook;
use anyhow::{anyhow, ensure, Context, Result};
use serde_json::{json, Map, Value};
use std::collections::HashMap;

type Object = Map<String, Value>;
const MAX_XML_NESTING: usize = 256;

/// Legacy style files are optional; preserve the original bytes even when they
/// contain definitions this decoder cannot interpret.
pub(super) fn read_styles(bytes: &[u8]) -> HashMap<String, Object> {
    std::str::from_utf8(bytes)
        .ok()
        .and_then(|text| parse_elements(text).ok())
        .map(|root| legacy_style_table(&root))
        .unwrap_or_default()
}

#[derive(Default)]
struct Element {
    name: String,
    attrs: HashMap<String,String>,
    qualified_attrs: Object,
    children: Vec<Element>,
    text: String,
}

impl Element {
    fn from_start(e: &quick_xml::events::BytesStart<'_>) -> Result<Self> {
        let mut node = Self { name: String::from_utf8_lossy(e.local_name().as_ref()).into_owned(), ..Default::default() };
        for attr in e.attributes() {
            let attr = attr?;
            let key = String::from_utf8_lossy(attr.key.local_name().as_ref()).into_owned();
            let qualified = String::from_utf8_lossy(attr.key.as_ref()).into_owned();
            let value = attr.unescape_value()?.into_owned();
            if qualified != "xmlns" && !qualified.starts_with("xmlns:") {
                node.qualified_attrs.insert(qualified,json!(value));
            }
            node.attrs.insert(key,value);
        }
        Ok(node)
    }
    fn child(&self,name:&str) -> Option<&Self> { self.children.iter().find(|c| c.name == name) }
    fn group(&self,name:&str) -> &[Self] { self.child(name).map_or(&[],|n| &n.children) }
    fn value(&self,key:&str) -> Value { self.attrs.get(key).map_or(Value::Null, |s| json!(s)) }
    fn title(&self) -> &str { self.child("title").map_or("",|v| v.text.as_str()) }

    fn topic(&self,styles:&HashMap<String,Object>) -> Value {
        let mut raw = json!({"id":self.value("id"),"title":self.title(),"class":"topic"});
        for (xml,json_key) in [("structure-class","structureClass"),("href","href"),("branch","branch"),("style-id","legacyStyleId")] {
            if let Some(s) = self.attrs.get(xml) { raw[json_key] = json!(s); }
        }
        let mut properties = self.attrs.get("style-id").and_then(|id| styles.get(id)).cloned().unwrap_or_default();
        for child in &self.children {
            if child.name=="style" {
                for group in child.children.iter().filter(|g| g.name=="topic-properties") { properties.extend(group.qualified_attrs.clone()); }
            } else if child.name=="topic-properties" { properties.extend(child.qualified_attrs.clone()); }
        }
        for (k,v) in &self.qualified_attrs {
            if k.starts_with("svg:") || k.starts_with("fo:") || matches!(k.as_str(),"border-line-color"|"border-line-width"|"line-color"|"line-pattern"|"line-width"|"shape-class") {
                properties.insert(k.clone(),v.clone());
            }
        }
        if !properties.is_empty() { raw["style"] = json!({"id":self.value("style-id"),"properties":properties}); }
        for group in self.group("children").iter().filter(|n| n.name=="topics") {
            let kind = group.attrs.get("type").map_or("attached",String::as_str);
            raw["children"][kind] = json!(group.children.iter().filter(|n| n.name == "topic").map(|child| child.topic(styles)).collect::<Vec<_>>());
        }
        if let Some(labels) = self.child("labels") {
            raw["labels"] = json!(labels.children.iter().filter(|n| n.name == "label").map(|n| &n.text).collect::<Vec<_>>());
        }
        if let Some(notes) = self.child("notes") {
            for key in ["plain","html"] {
                if let Some(note) = notes.child(key) { raw["notes"][key]["content"] = json!(note.text); }
            }
        }
        if let Some(image) = self.child("img").or_else(|| self.child("image")) { raw["image"] = json!(image.attrs); }
        if let Some(position) = self.child("position") {
            if let (Some(x),Some(y)) = (position.attrs.get("x").and_then(|v| v.parse::<f64>().ok()),position.attrs.get("y").and_then(|v| v.parse::<f64>().ok())) {
                raw["position"] = json!({"x":x,"y":y});
            }
        }
        if let Some(markers) = self.child("marker-refs") {
            raw["markers"] = json!(markers.children.iter().filter_map(|n| n.attrs.get("marker-id")).map(|id| json!({"markerId":id})).collect::<Vec<_>>());
        }
        for (key,typ) in [("boundaries","boundary"),("summaries","summary")] {
            if let Some(values) = self.child(key) {
                raw[key] = json!(values.children.iter().filter(|n| n.name==typ).map(|n|
                    json!({"id":n.value("id"),"title":n.title(),"range":n.value("range"),"topicId":n.value("topic-id")})).collect::<Vec<_>>());
            }
        }
        raw
    }
}

fn legacy_style_table(root:&Element) -> HashMap<String,Object> {
    let mut definitions=HashMap::new();
    let mut stack=vec![root];
    while let Some(node)=stack.pop() {
        if node.name=="style" && node.attrs.get("type").is_none_or(|t| t=="topic") {
            if let Some(id)=node.attrs.get("id") {
                let mut properties=Object::new();
                for g in node.children.iter().filter(|g| g.name=="topic-properties") { properties.extend(g.qualified_attrs.clone()); }
                definitions.entry(id.clone()).or_insert(properties);
            }
        }
        stack.extend(node.children.iter().rev());
    }
    definitions
}

fn parse_elements(xml: &str) -> Result<Element> {
    use quick_xml::{events::Event, Reader};

    let mut reader = Reader::from_str(xml);
    let mut stack = vec![Element::default()];
    loop {
        match reader.read_event()? {
            Event::Start(event) => {
                ensure!(
                    stack.len() < MAX_XML_NESTING,
                    "legacy XMind XML nesting exceeds limit"
                );
                stack.push(Element::from_start(&event)?);
            }
            Event::Empty(event) => {
                stack
                    .last_mut()
                    .context("unmatched closing XML tag")?
                    .children
                    .push(Element::from_start(&event)?);
            }
            Event::Text(text) => {
                stack
                    .last_mut()
                    .context("unmatched closing XML tag")?
                    .text
                    .push_str(&text.unescape()?);
            }
            Event::CData(text) => {
                stack
                    .last_mut()
                    .context("unmatched closing XML tag")?
                    .text
                    .push_str(std::str::from_utf8(text.as_ref())?);
            }
            Event::End(_) => {
                ensure!(stack.len() > 1, "unmatched closing XML tag");
                let node = stack.pop().context("unmatched closing XML tag")?;
                let parent = stack.last_mut().context("unmatched closing XML tag")?;
                if matches!(parent.name.as_str(), "html" | "p" | "span" | "body" | "plain") {
                    parent.text.push_str(&node.text);
                }
                parent.children.push(node);
            }
            Event::Eof => break,
            _ => {}
        }
    }
    ensure!(stack.len() == 1, "unterminated content.xml");
    let document = stack.pop().context("unterminated content.xml")?;
    ensure!(
        document.children.len() == 1,
        "legacy XML must contain a document element"
    );
    document
        .children
        .into_iter()
        .next()
        .context("legacy XML must contain a document element")
}

pub(super) fn decode_legacy_xml(xml: &str,styles:&HashMap<String,Object>) -> Result<Workbook> {
    let root = parse_elements(xml)?;
    let mut sheets = Vec::new();
    for s in root.children.iter().filter(|n| n.name=="sheet") {
        let topic = s.child("topic").ok_or_else(|| anyhow!("sheet has no root topic"))?;
        let mut sheet = json!({"id":s.value("id"),"title":s.title(),"rootTopic":topic.topic(styles)});
        sheet["relationships"] = json!(s.group("relationships").iter().filter(|n| n.name == "relationship").map(|r|
            json!({"id":r.value("id"),"title":r.title(),"end1Id":r.value("end1"),"end2Id":r.value("end2")})).collect::<Vec<_>>());
        sheets.push(decode_sheet(&sheet)?);
    }
    ensure!(!sheets.is_empty(),"no sheets in content.xml");
    Ok(Workbook::new(sheets))
}
