use super::{imported_sheet, labels, Element};
use crate::model::{Sheet, Topic, Workbook};
use anyhow::{ensure, Context, Result};
use serde_json::{json, Map, Value};
use std::collections::{BTreeMap, HashMap, HashSet};

const ATTRS: &str = "aexus.opml.attributes";
const SHEET_ATTRS: &[&str] = &[
    "_aexussheet",
    "aexus:sheet",
    "_aexussheetdata",
    "_id",
    "id",
    "xml:id",
    "text",
    "title",
];
const TOPIC_ATTRS: &[&str] = &[
    "_aexustopicdata",
    "_aexusrenderednote",
    "_aexusrenderedtitle",
    "text",
    "title",
    "_id",
    "id",
    "xml:id",
    "nodeid",
    "_note",
    "note",
    "description",
    "category",
    "tags",
    "url",
    "htmlurl",
    "xmlurl",
    "collapsed",
    "_collapsed",
    "_status",
    "colorindex",
    "colorhex",
    "documentid",
    "pageindex",
    "_aexusfloating",
    "aexus:floating",
    "floating",
    "free_node",
    "freenode",
];
// The study OPML colorHex is the native highlight swatch. Topic fill can be independently customized.
const SWATCHES: [&str; 16] = [
    "#FFFFAA", "#BEFFBE", "#ADD2FF", "#FFAABE", "#FFFF00", "#00FF00", "#00BEFF", "#FF0000",
    "#FF8000", "#008040", "#003EB3", "#CF1B11", "#FFFFFF", "#DADADA", "#B4B4B4", "#C39DE0",
];

fn object(data: &str, context: &'static str) -> Result<Map<String, Value>> {
    serde_json::from_str(data).context(context)
}

fn custom_attrs(element: &Element, known: &[&str], fields: &mut HashMap<String, Value>) {
    let attrs: Map<_, _> = element
        .attrs
        .iter()
        .filter(|(key, value)| {
            !known.contains(&key.as_str()) && !(key.as_str() == "type" && value.as_str() == "link")
        })
        .filter_map(|(key, value)| {
            element
                .attr_names
                .get(key)
                .map(|name| (name.clone(), json!(value)))
        })
        .collect();
    if attrs.is_empty() {
        fields.remove(ATTRS);
    } else {
        fields.insert(ATTRS.to_owned(), Value::Object(attrs));
    }
}

fn choose_attr<'a>(e: &'a Element, keys: &[&str], original: &str) -> Option<&'a str> {
    let mut present = keys.iter().filter_map(|key| e.attr(&[*key]));
    present
        .clone()
        .find(|v| *v != original)
        .or_else(|| present.next())
}

fn update_extra(topic: &mut Topic, canonical: &str, alias: &str, value: Option<Value>) {
    if let Some(value) = value {
        let key = if topic.extras.contains_key(canonical) || !topic.extras.contains_key(alias) {
            canonical
        } else {
            alias
        };
        if topic.extras.get(key) != Some(&value) {
            topic.extras.insert(key.into(), value.clone());
        }
        if canonical != alias
            && topic.extras.contains_key(canonical)
            && topic.extras.contains_key(alias)
        {
            topic.extras.insert(alias.into(), value);
        }
    } else {
        topic.extras.remove(canonical);
        topic.extras.remove(alias);
    }
}

#[derive(Default)]
struct TopicIDs {
    ids: HashSet<String>,
    changed: HashMap<String, String>,
}

fn read_topic(e: &Element, ids: &mut TopicIDs) -> Result<Topic> {
    let standard_id = e
        .attr(&["_id", "id", "xml:id", "nodeid"])
        .filter(|s| !s.is_empty());
    let metadata = e.attr(&["_aexustopicdata"]);
    let mut topic = if let Some(metadata) = metadata {
        let mut data = object(metadata, "Invalid OPML topic extension")?;
        data.remove("children");
        serde_json::from_value(Value::Object(data)).context("Invalid OPML topic model")?
    } else {
        let mut topic = Topic::new("Topic");
        if let Some(key) = standard_id {
            topic.id = key.to_owned();
            topic.foreign_id = Some(key.to_owned());
        }
        topic
    };
    if let Some(key) = standard_id.filter(|&key| key != topic.id) {
        ids.changed.insert(topic.id.clone(), key.to_owned());
        topic.id = key.to_owned();
    }
    ensure!(
        ids.ids.insert(topic.id.to_ascii_lowercase()),
        "Duplicate topic ID: {}",
        topic.id
    );
    if let Some(title) = e.attr(&["text", "title"]) {
        if metadata.is_none() || e.attr(&["_aexusrenderedtitle"]) != Some(title) {
            topic.title = title.to_owned();
        }
    }
    let visible = e
        .attr(&["_note", "note", "description"])
        .unwrap_or_default();
    if metadata.is_none() || e.attr(&["_aexusrenderednote"]) != Some(visible) {
        topic.notes = visible.to_owned();
    }
    topic.link = e
        .attr(&["url", "htmlurl", "xmlurl"])
        .filter(|s| !s.is_empty())
        .map(str::to_owned);
    let original = topic.labels.join(",");
    let rendered = choose_attr(e, &["category", "tags"], &original).unwrap_or_default();
    if rendered != original {
        topic.labels = labels(rendered);
    }
    let before = topic.collapsed.to_string();
    topic.collapsed = choose_attr(e, &["collapsed", "_collapsed"], &before)
        .is_some_and(|s| s.eq_ignore_ascii_case("true") || s == "1")
        || e.attr(&["_status"])
            .is_some_and(|s| s.eq_ignore_ascii_case("closed"));
    if let Some(node) = e.attr(&["nodeid"]) {
        if node != topic.id || topic.extras.contains_key("aexus.margin.legacyNodeID") {
            topic
                .extras
                .insert("aexus.margin.legacyNodeID".into(), json!(node));
        }
    }
    let doc = e
        .attr(&["documentid"])
        .filter(|s| !s.is_empty())
        .map(|s| json!(s));
    let page = e
        .attr(&["pageindex"])
        .filter(|s| !s.is_empty())
        .map(str::parse::<u32>)
        .transpose()
        .context("Invalid OPML pageIndex")?;
    ensure!(
        page.is_none_or(|n| n <= i32::MAX as u32),
        "OPML pageIndex exceeds supported range"
    );
    let color = e
        .attr(&["colorindex"])
        .filter(|s| !s.is_empty())
        .map(str::parse::<i32>)
        .transpose()
        .context("Invalid OPML colorIndex")?;
    let hex = e.attr(&["colorhex"]).filter(|s| !s.is_empty());
    let original_color = topic.color_index();
    if doc.as_ref().and_then(Value::as_str) != topic.document_id() {
        update_extra(&mut topic, "aexusDocumentID", "documentID", doc);
    }
    if page.map(|v| v as i32) != topic.page_index() {
        update_extra(
            &mut topic,
            "aexusPageIndex",
            "pageIndex",
            page.map(|v| json!(v)),
        );
    }
    let color = color.map(|n| n.clamp(0, 15)).or_else(|| {
        hex.and_then(|h| {
            SWATCHES
                .iter()
                .position(|x| x.eq_ignore_ascii_case(h))
                .map(|i| i as i32)
        })
    });
    if color != original_color {
        update_extra(
            &mut topic,
            "aexusColorIndex",
            "colorIndex",
            color.map(|v| json!(v)),
        );
    }
    let index_hex = color.and_then(|i| SWATCHES.get(i as usize)).copied();
    let existing_hex = topic
        .extras
        .get("aexusColorHex")
        .or_else(|| topic.extras.get("colorHex"))
        .and_then(Value::as_str);
    if let Some(h) = hex {
        if existing_hex.is_some_and(|v| v != h)
            || (existing_hex.is_none() && !index_hex.is_some_and(|v| v.eq_ignore_ascii_case(h)))
        {
            update_extra(&mut topic, "aexusColorHex", "colorHex", Some(json!(h)));
        }
        if metadata.is_none() {
            topic.style.fill = Some(h.into());
        }
    } else if existing_hex.is_some() {
        update_extra(&mut topic, "aexusColorHex", "colorHex", None);
    }
    custom_attrs(e, TOPIC_ATTRS, &mut topic.native_fields);
    topic.children = e
        .children()
        .filter(|c| c.name == "outline")
        .map(|c| read_topic(c, ids))
        .collect::<Result<_>>()?;
    Ok(topic)
}

fn remap_layout(sheet: &mut Sheet, ids: &TopicIDs) {
    fn gather<'a>(t: &'a Topic, found: &mut HashSet<&'a str>) {
        found.insert(&t.id);
        if let Some(foreign) = &t.foreign_id {
            found.insert(foreign);
        }
        for child in &t.children {
            gather(child, found);
        }
    }
    let mut live = HashSet::new();
    gather(&sheet.root, &mut live);
    for t in &sheet.floating {
        gather(t, &mut live);
    }
    let keep = |id: &mut String| {
        if let Some(new) = ids.changed.get(id) {
            id.clone_from(new);
        }
        live.contains(id.as_str())
    };
    sheet
        .relationships
        .retain_mut(|r| keep(&mut r.source) && keep(&mut r.target));
    for b in &mut sheet.boundaries {
        b.topics.retain_mut(&keep);
    }
    for s in &mut sheet.summaries {
        s.topics.retain_mut(&keep);
    }
    sheet.boundaries.retain(|b| !b.topics.is_empty() || b.fixed_rect().is_some());
    sheet.summaries.retain(|s| !s.topics.is_empty());
}

pub(super) fn decode(doc: Element) -> Result<Workbook> {
    ensure!(doc.name == "opml", "Expected <opml> document root");
    let head = doc.child("head");
    let title = head
        .and_then(|h| h.child("title"))
        .map(Element::text)
        .filter(|t| !t.is_empty())
        .unwrap_or_else(|| "Imported OPML".into());
    let body = doc.child("body").context("OPML is missing <body>")?;
    let top: Vec<_> = body.children().filter(|c| c.name == "outline").collect();
    let wrapper = |e: &Element| {
        e.truth(&["_aexussheet", "aexus:sheet"])
            || (title == "Aexus Reader"
                && e.attr(&["_id", "id", "_note", "url", "htmlurl", "category"])
                    .is_none()
                && e.child("outline")
                    .is_some_and(|c| c.attr(&["_id"]).is_some()))
    };
    let mut changed_sheets = HashMap::new();
    let mut sheets = Vec::new();
    if !top.is_empty() && top.iter().all(|e| wrapper(e)) {
        for e in top {
            let mut ids = TopicIDs::default();
            let name = e.attr(&["text", "title"]).unwrap_or(&title);
            let mut root = None;
            let mut floating = Vec::new();
            for c in e.children().filter(|c| c.name == "outline") {
                let t = read_topic(c, &mut ids)?;
                if root.is_none() && !c.floating() {
                    root = Some(t);
                } else {
                    floating.push(t);
                }
            }
            let root = root.unwrap_or_else(|| Topic::new(name));
            let mut sheet = if let Some(metadata) = e.attr(&["_aexussheetdata"]) {
                let mut data = object(metadata, "Invalid OPML sheet extension")?;
                data.insert("root".into(), json!({"id":"root"}));
                data.remove("floating");
                let mut sheet: Sheet = serde_json::from_value(Value::Object(data))
                    .context("Invalid OPML sheet model")?;
                sheet.root = root;
                sheet
            } else {
                imported_sheet(name, root)
            };
            sheet.title = name.to_owned();
            sheet.floating = floating;
            if let Some(key) = e.attr(&["_id", "id", "xml:id"]).filter(|k| !k.is_empty()) {
                if key != sheet.id {
                    changed_sheets.insert(sheet.id.clone(), key.to_owned());
                    sheet.id = key.to_owned();
                }
            }
            custom_attrs(e, SHEET_ATTRS, &mut sheet.native_fields);
            remap_layout(&mut sheet, &ids);
            sheets.push(sheet);
        }
    } else {
        let mut ids = TopicIDs::default();
        let mut roots = Vec::new();
        let mut floating = Vec::new();
        for e in top {
            let t = read_topic(e, &mut ids)?;
            if e.floating() {
                floating.push(t);
            } else {
                roots.push(t);
            }
        }
        let mut sheet = if roots.len() == 1 {
            imported_sheet("", roots.remove(0))
        } else {
            imported_sheet(&title, Topic::with_children(&title, roots))
        };
        sheet.floating = floating;
        sheets.push(sheet);
    }
    let mut seen = HashSet::new();
    ensure!(
        sheets
            .iter()
            .all(|s| seen.insert(s.id.to_ascii_lowercase())),
        "Duplicate OPML sheet ID"
    );
    let mut book = if let Some(data) = head.and_then(|h| h.child("_aexusworkbookdata")) {
        let mut value = object(&data.text(), "Invalid OPML workbook extension")?;
        value.insert("sheets".into(), json!([]));
        let mut book: Workbook =
            serde_json::from_value(Value::Object(value)).context("Invalid OPML workbook model")?;
        book.sheets = sheets;
        book
    } else {
        Workbook::new(sheets)
    };
    for key in ["activeSheetId", "activeSheetID"] {
        if let Some(id) = book.metadata.get_mut(key) {
            if let Some(new) = id.as_str().and_then(|k| changed_sheets.get(k)) {
                *id = json!(new);
            }
        }
    }
    custom_attrs(&doc, &["version"], &mut book.native_fields);
    Ok(book)
}

fn xml_text(out: &mut String, value: &str) -> Result<()> {
    for c in value.chars() {
        match c {
            '&' => out.push_str("&amp;"),
            '<' => out.push_str("&lt;"),
            '>' => out.push_str("&gt;"),
            '"' => out.push_str("&quot;"),
            '\'' => out.push_str("&apos;"),
            '\n' => out.push_str("&#10;"),
            '\r' => out.push_str("&#13;"),
            '\t' => out.push_str("&#9;"),
            c if c < ' ' || matches!(c, '\u{fffe}' | '\u{ffff}') => {
                anyhow::bail!("OPML cannot encode XML character U+{:04X}", c as u32)
            }
            _ => out.push(c),
        }
    }
    Ok(())
}

fn attr(out: &mut String, name: &str, value: &str) -> Result<()> {
    out.push(' ');
    out.push_str(name);
    out.push_str("=\"");
    xml_text(out, value)?;
    out.push('"');
    Ok(())
}

fn write_custom_attrs(out: &mut String, data: &Value, known: &[&str]) -> Result<()> {
    let Some(attrs) = data[ATTRS].as_object() else {
        return Ok(());
    };
    for (key, value) in attrs.iter().collect::<BTreeMap<_, _>>() {
        if known.contains(&key.to_ascii_lowercase().as_str()) {
            continue;
        }
        let mut chars = key.chars();
        ensure!(
            chars
                .next()
                .is_some_and(|c| c == '_' || c == ':' || c.is_alphabetic())
                && chars.all(|c| matches!(c, '_' | ':' | '-' | '.') || c.is_alphanumeric()),
            "Invalid OPML attribute name {key}"
        );
        if let Some(v) = value.as_str() {
            attr(out, key, v)?;
        }
    }
    Ok(())
}

fn array_field(v: &mut Value, key: &str) -> Result<Vec<Value>> {
    match v
        .as_object_mut()
        .context("Invalid OPML model object")?
        .remove(key)
    {
        Some(Value::Array(rows)) => Ok(rows),
        None => Ok(Vec::new()),
        _ => anyhow::bail!("Invalid OPML array {key}"),
    }
}

fn write_topic(
    out: &mut String,
    mut data: Value,
    notes: &HashMap<String, String>,
    display_titles: &HashMap<String, String>,
    floating: bool,
    depth: usize,
) -> Result<()> {
    ensure!(depth <= 250, "OPML outline nesting exceeds supported depth");
    let children = array_field(&mut data, "children")?;
    out.push_str("<outline");
    let id = data["id"].as_str().context("Topic is missing its ID")?;
    let title = data["title"].as_str().unwrap_or_default();
    let display = display_titles.get(id).map_or(title, String::as_str);
    attr(out, "text", display)?;
    if display != title {
        attr(out, "_aexusRenderedTitle", display)?;
    }
    attr(out, "_id", id)?;
    let extras = &data["extras"];
    attr(
        out,
        "nodeID",
        extras["aexus.margin.legacyNodeID"].as_str().unwrap_or(id),
    )?;
    if floating {
        attr(out, "_aexusFloating", "true")?;
    }
    let raw = data["notes"].as_str().unwrap_or_default();
    let visible = notes.get(id).map_or(raw, String::as_str);
    if !visible.is_empty() {
        attr(out, "_note", visible)?;
    }
    if visible != raw {
        attr(out, "_aexusRenderedNote", visible)?;
    }
    let tags = data["labels"]
        .as_array()
        .into_iter()
        .flatten()
        .filter_map(Value::as_str)
        .collect::<Vec<_>>()
        .join(",");
    if !tags.is_empty() {
        attr(out, "category", &tags)?;
        attr(out, "tags", &tags)?;
    }
    if let Some(url) = data["link"].as_str().filter(|s| !s.is_empty()) {
        if data[ATTRS].get("type").is_none() {
            attr(out, "type", "link")?;
        }
        attr(out, "url", url)?;
    }
    if data["collapsed"] == true {
        attr(out, "collapsed", "true")?;
        attr(out, "_collapsed", "true")?;
    }
    if let Some(doc) = extras["aexusDocumentID"]
        .as_str()
        .or(extras["documentID"].as_str())
    {
        attr(out, "documentID", doc)?;
    }
    if let Some(page) = extras["aexusPageIndex"]
        .as_i64()
        .or(extras["pageIndex"].as_i64())
    {
        attr(out, "pageIndex", &page.to_string())?;
    }
    let color = extras["aexusColorIndex"]
        .as_i64()
        .or(extras["colorIndex"].as_i64());
    if let Some(color) = color {
        attr(out, "colorIndex", &color.to_string())?;
    }
    let default_hex = color
        .and_then(|i| usize::try_from(i).ok())
        .and_then(|i| SWATCHES.get(i))
        .copied();
    if let Some(hex) = extras["aexusColorHex"]
        .as_str()
        .or(extras["colorHex"].as_str())
        .or(default_hex)
    {
        attr(out, "colorHex", hex)?;
    }
    write_custom_attrs(out, &data, TOPIC_ATTRS)?;
    attr(out, "_aexusTopicData", &serde_json::to_string(&data)?)?;
    if children.is_empty() {
        out.push_str("/>\n");
    } else {
        out.push_str(">\n");
        for c in children {
            write_topic(out, c, notes, display_titles, false, depth + 1)?;
        }
        out.push_str("</outline>\n");
    }
    Ok(())
}

/// Export every sheet and its data while leaving the standard OPML outline editable.
pub fn export_opml(workbook: &Workbook) -> Result<String> {
    export_opml_with_notes(workbook, &HashMap::new())
}

/// The reader supplies study-specific visible notes keyed by local topic ID. The original
/// notes remain in the topic extension so an unchanged projection can be imported losslessly.
pub fn export_opml_with_notes(
    workbook: &Workbook,
    rendered_notes: &HashMap<String, String>,
) -> Result<String> {
    export_opml_with_context(workbook, rendered_notes, "Aexus Reader", &HashMap::new())
}

pub fn export_opml_with_context(
    workbook: &Workbook,
    rendered_notes: &HashMap<String, String>,
    head_title: &str,
    display_titles: &HashMap<String, String>,
) -> Result<String> {
    let mut data = serde_json::to_value(workbook)?;
    let sheets = array_field(&mut data, "sheets")?;
    ensure!(!sheets.is_empty(), "OPML workbook has no sheets");
    let mut out = String::from("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<opml version=\"2.0\"");
    write_custom_attrs(&mut out, &data, &["version"])?;
    out.push_str("><head><title>");
    xml_text(&mut out, head_title)?;
    out.push_str("</title>");
    if let Some(obj) = data.as_object_mut() {
        for key in ["metadata", "manifest", "resources"] {
            if obj
                .get(key)
                .and_then(Value::as_object)
                .is_some_and(|obj| obj.is_empty())
            {
                obj.remove(key);
            }
        }
        if !obj.is_empty() {
            out.push_str("<_aexusWorkbookData>");
            xml_text(&mut out, &serde_json::to_string(&data)?)?;
            out.push_str("</_aexusWorkbookData>");
        }
    }
    out.push_str("</head><body>\n");
    for mut sheet in sheets {
        let root = sheet
            .as_object_mut()
            .and_then(|m| m.remove("root"))
            .context("Sheet has no root")?;
        let floating = array_field(&mut sheet, "floating")?;
        out.push_str("<outline");
        attr(&mut out, "_aexusSheet", "true")?;
        attr(
            &mut out,
            "_id",
            sheet["id"].as_str().context("Sheet has no ID")?,
        )?;
        attr(
            &mut out,
            "text",
            sheet["title"].as_str().unwrap_or_default(),
        )?;
        write_custom_attrs(&mut out, &sheet, SHEET_ATTRS)?;
        attr(&mut out, "_aexusSheetData", &serde_json::to_string(&sheet)?)?;
        out.push_str(">\n");
        write_topic(&mut out, root, rendered_notes, display_titles, false, 0)?;
        for topic in floating {
            write_topic(&mut out, topic, rendered_notes, display_titles, true, 0)?;
        }
        out.push_str("</outline>\n");
    }
    out.push_str("</body></opml>\n");
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::import_outline;
    use crate::model::{Point2D, Relationship};

    #[test]
    fn workbook_extension_preserves_resources_layout_and_rendered_study_notes() -> Result<()> {
        let mut root = Topic::new("引文 & \"求知\"\n第二行");
        root.foreign_id = Some("foreign-topic".into());
        root.labels = vec!["甲,乙".into(), "科学".into()];
        root.notes = "原笔记\n🚀".into();
        root.set_source_metadata(Some("capture"), Some("PDF"), Some(0), Some(2));
        root.style.fill = Some("#7691FA".into());
        root.native_fields
            .insert("xfocus".into(), json!({"unknown":true}));
        let mut floating = Topic::new("浮动");
        floating.position = Some(Point2D::new(-12., 90.));
        floating.children.push(Topic::new("子 & 孙"));
        let mut sheet = Sheet::new("资料 & A", root);
        sheet.foreign_id = Some("external-sheet".into());
        sheet
            .relationships
            .push(Relationship::new(&sheet.root.id, &floating.id, "到原页"));
        sheet.floating.push(floating);
        let mut book = Workbook::new(vec![sheet, Sheet::new("第二表", Topic::new("二"))]);
        let topic_id = book.sheets[0].root.id.clone();
        book.metadata
            .insert("activeSheetId".into(), json!(book.sheets[1].id));
        book.resources
            .insert("resources/图.png".into(), "AAECAwQ=".into());
        book.manifest.insert("vendor".into(), json!(7));
        let rendered = "🧠 {{c1::理解::提示}}\n[批注] \"A & B\"\n来源：讲义 · 第 1 页";
        let notes = HashMap::from([(topic_id.clone(), rendered.into())]);
        let display_titles = HashMap::from([(topic_id, "读者 <摘录>".into())]);
        let projected = export_opml_with_context(&book, &notes, "学习集 & 一", &display_titles)?;
        assert!(projected.contains("<title>学习集 &amp; 一</title>"));
        assert_eq!(import_outline(&projected, "opml")?, book);
        let external = projected.replacen("text=\"读者 &lt;摘录&gt;\"", "text=\"外部标题\"", 1);
        assert_eq!(
            import_outline(&external, "opml")?.sheets[0].root.title,
            "外部标题"
        );
        let xml = export_opml_with_notes(&book, &notes)?;
        assert_eq!(xml.matches("AAECAwQ=").count(), 1);
        assert!(xml.contains("_aexusRenderedNote="));
        assert_eq!(import_outline(&xml, "opml")?, book);
        let start = xml.find("_note=\"").unwrap() + "_note=\"".len();
        let end = start + xml[start..].find('"').unwrap();
        let mut edited = xml;
        edited.replace_range(start..end, "外部编辑&#10;第二行 &amp; 第三行");
        let result = import_outline(&edited, "opml")?;
        assert_eq!(result.sheets[0].root.notes, "外部编辑\n第二行 & 第三行");
        assert_eq!(result.sheets[0].root.excerpt_id(), Some("capture"));
        Ok(())
    }

    #[test]
    fn external_outline_attributes_and_structure_win_over_embedded_model() -> Result<()> {
        let mut t = Topic::new("Before");
        t.link = Some("https://example.org".into());
        t.collapsed = true;
        t.children.push(Topic::new("Remove"));
        let mut s = Sheet::new("Book", t);
        s.relationships.push(Relationship::new(
            &s.root.id,
            &s.root.children[0].id,
            "edge",
        ));
        let mut xml = export_opml(&Workbook::single_sheet(s))?;
        xml = xml
            .replace("text=\"Before\"", "text=\"After\"")
            .replace("url=\"https://example.org\"", "url=\"\"")
            .replace("collapsed=\"true\"", "collapsed=\"false\"");
        let start = xml.find("<outline text=\"Remove\"").unwrap();
        let end = start + xml[start..].find("/>").unwrap() + 2;
        xml.replace_range(start..end, "");
        let result = import_outline(&xml, "opml")?;
        let sheet = &result.sheets[0];
        assert_eq!(sheet.root.title, "After");
        assert_eq!(sheet.root.link, None);
        assert!(!sheet.root.collapsed);
        assert!(sheet.root.children.is_empty());
        assert!(sheet.relationships.is_empty());
        Ok(())
    }

    #[test]
    fn reads_pre_extension_study_attributes_and_foreign_opml() -> Result<()> {
        let xml = r##"<opml version="2.0" xmlns:vendor="urn:vendor"><head><title>课程</title></head><body>
          <outline text="引用" nodeID="native-node" tags="文献, 研究" documentID="pdf" pageIndex="0"
            colorIndex="2" colorHex="#ADD2FF" _status="closed" vendor:Focus="yes"
            _note="笔记 &amp; 标注&#10;正文" /></body></opml>"##;
        let book = import_outline(xml, "opml")?;
        let t = &book.sheets[0].root;
        assert_eq!(t.id, "native-node");
        assert!(t.collapsed);
        assert_eq!(t.labels, vec!["文献", "研究"]);
        assert_eq!(t.document_id(), Some("pdf"));
        assert_eq!(t.page_index(), Some(0));
        assert_eq!(t.color_index(), Some(2));
        assert_eq!(t.notes, "笔记 & 标注\n正文");
        let out = export_opml(&book)?;
        assert!(out.contains("vendor:Focus=\"yes\""));
        assert!(out.contains("xmlns:vendor=\"urn:vendor\""));
        assert_eq!(import_outline(&out, "opml")?, book);
        Ok(())
    }
}
