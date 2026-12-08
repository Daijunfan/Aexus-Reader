use crate::model::{Relationship, Sheet, Skeleton, TaskInfo, Topic, Workbook};
use anyhow::{bail, ensure, Context, Result};
use quick_xml::events::{BytesStart, Event};
use quick_xml::Reader;
use std::collections::{HashMap, HashSet};

mod opml_codec;
pub use opml_codec::{export_opml, export_opml_with_context, export_opml_with_notes};

pub fn import_outline(source: &str, format: &str) -> Result<Workbook> {
    let source = source.trim_start_matches('\u{feff}');
    match format
        .trim()
        .trim_start_matches('.')
        .to_ascii_lowercase()
        .as_str()
    {
        "opml" => opml_codec::decode(xml(source)?),
        "mm" | "freemind" | "freeplane" => freemind(xml(source)?),
        "txt" | "text" | "plain" | "plaintext" | "outline" => plain_text(source),
        other => bail!("Unsupported outline format: {other}"),
    }
}

enum Part {
    Text(String),
    Element(Element),
}

struct Element {
    name: String,
    attrs: HashMap<String, String>,
    attr_names: HashMap<String, String>,
    parts: Vec<Part>,
}

impl Element {
    fn read(e: &BytesStart<'_>, reader: &Reader<&[u8]>) -> Result<Self> {
        let name = std::str::from_utf8(e.local_name().as_ref())?.to_ascii_lowercase();
        let mut attrs = HashMap::new();
        let mut attr_names = HashMap::new();
        for a in e.attributes() {
            let a = a?;
            let original = std::str::from_utf8(a.key.as_ref())?;
            let key = original.to_ascii_lowercase();
            attr_names.insert(key.clone(), original.to_owned());
            attrs.insert(
                key,
                a.decode_and_unescape_value(reader.decoder())?.into_owned(),
            );
        }
        Ok(Self {
            name,
            attrs,
            attr_names,
            parts: Vec::new(),
        })
    }

    fn children(&self) -> impl Iterator<Item = &Element> {
        self.parts.iter().filter_map(|p| match p {
            Part::Element(e) => Some(e),
            _ => None,
        })
    }

    fn child(&self, name: &str) -> Option<&Element> {
        self.children().find(|e| e.name == name)
    }

    fn attr(&self, keys: &[&str]) -> Option<&str> {
        keys.iter()
            .find_map(|&k| self.attrs.get(k).map(String::as_str))
    }

    fn truth(&self, keys: &[&str]) -> bool {
        self.attr(keys)
            .is_some_and(|v| v.eq_ignore_ascii_case("true") || v == "1")
    }

    fn floating(&self) -> bool {
        self.truth(&[
            "_aexusfloating",
            "aexus:floating",
            "floating",
            "free_node",
            "freenode",
        ])
    }

    fn write_text(&self, out: &mut String) {
        if matches!(self.name.as_str(), "head" | "style" | "script") {
            return;
        }
        if self.name == "br" {
            out.push('\n');
            return;
        }
        let block = matches!(self.name.as_str(), "p" | "div" | "li" | "tr");
        if block && !out.is_empty() && !out.ends_with('\n') {
            out.push('\n');
        }
        for p in &self.parts {
            match p {
                Part::Text(t) if t.contains('\n') && t.trim().is_empty() => (),
                Part::Text(t) => out.push_str(t),
                Part::Element(e) => e.write_text(out),
            }
        }
        if block && !out.ends_with('\n') {
            out.push('\n');
        }
    }

    fn text(&self) -> String {
        let mut out = String::new();
        self.write_text(&mut out);
        out.trim().to_owned()
    }
}

fn xml(source: &str) -> Result<Element> {
    let mut reader = Reader::from_str(source);
    let mut stack: Vec<Element> = Vec::new();
    let mut root = None;
    loop {
        match reader.read_event().context("Malformed outline XML")? {
            Event::Start(e) => {
                ensure!(stack.len() < 256, "Outline XML nesting exceeds 256 levels");
                stack.push(Element::read(&e, &reader)?);
            }
            Event::Empty(e) => attach(Element::read(&e, &reader)?, &mut stack, &mut root)?,
            Event::End(_) => {
                let element = stack.pop().context("Unexpected closing outline tag")?;
                attach(element, &mut stack, &mut root)?;
            }
            Event::Text(t) => {
                let text = t.unescape()?.into_owned();
                if let Some(e) = stack.last_mut() {
                    e.parts.push(Part::Text(text));
                } else {
                    ensure!(text.trim().is_empty(), "Unexpected text outside XML root");
                }
            }
            Event::CData(t) => {
                let e = stack.last_mut().context("CDATA outside XML root")?;
                e.parts
                    .push(Part::Text(std::str::from_utf8(t.as_ref())?.to_owned()));
            }
            Event::Eof => break,
            _ => (),
        }
    }
    ensure!(stack.is_empty(), "Truncated outline XML");
    root.context("Missing outline XML root")
}

fn attach(e: Element, stack: &mut [Element], root: &mut Option<Element>) -> Result<()> {
    if let Some(parent) = stack.last_mut() {
        parent.parts.push(Part::Element(e));
    } else {
        ensure!(root.is_none(), "Multiple XML document roots");
        *root = Some(e);
    }
    Ok(())
}

fn imported_sheet(title: &str, root: Topic) -> Sheet {
    let title = if title.trim().is_empty() {
        root.title.clone()
    } else {
        title.to_owned()
    };
    let mut sheet = Sheet::new(title, root);
    sheet.skeleton = Skeleton::Mindmap;
    sheet.theme = "aurora".into();
    sheet.tapered_default = true;
    sheet
}

fn labels(value: &str) -> Vec<String> {
    value
        .split(',')
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(str::to_owned)
        .collect()
}

fn append_line(target: &mut String, value: &str) {
    if !target.is_empty() {
        target.push('\n');
    }
    target.push_str(value);
}

fn set_id(
    topic: &mut Topic,
    input: Option<&str>,
    freemind: bool,
    ids: &mut HashSet<String>,
) -> Result<()> {
    if let Some(raw) = input.filter(|id| !id.trim().is_empty()) {
        // Native FreeMind exports add ID_ before the workbook UUID. Retain
        // arbitrary third-party IDs verbatim, including numeric ID_ values.
        let canonical = if freemind {
            raw.strip_prefix("ID_")
                .filter(|s| uuid::Uuid::parse_str(s).is_ok())
                .unwrap_or(raw)
        } else {
            raw
        };
        topic.id = canonical.to_owned();
        topic.foreign_id = Some(raw.to_owned());
    }
    ensure!(
        ids.insert(topic.id.to_ascii_lowercase()),
        "Duplicate topic ID: {}",
        topic.id
    );
    Ok(())
}

#[derive(Default)]
struct FreeMindSheet {
    ids: HashSet<String>,
    floating: Vec<Topic>,
    arrows: Vec<(String, String, Option<String>)>,
    original_ids: HashMap<String, String>,
}

impl FreeMindSheet {
    fn topic(&mut self, e: &Element) -> Result<Topic> {
        let mut t = Topic::new(e.attr(&["text"]).unwrap_or("Topic"));
        set_id(&mut t, e.attr(&["id", "xml:id"]), true, &mut self.ids)?;
        if let Some(raw) = e.attr(&["id", "xml:id"]) {
            self.original_ids.insert(raw.to_owned(), t.id.clone());
        }
        t.link = e
            .attr(&["link"])
            .filter(|s| !s.is_empty())
            .map(str::to_owned);
        t.collapsed = e.truth(&["folded"]);
        t.style.fill = e.attr(&["background_color"]).map(str::to_owned);
        t.style.text_color = e.attr(&["color"]).map(str::to_owned);
        for c in e.children() {
            match c.name.as_str() {
                "node" => {
                    let child = self.topic(c)?;
                    if c.floating() {
                        self.floating.push(child);
                    } else {
                        t.children.push(child);
                    }
                }
                "icon" => {
                    if let Some(mark) = c.attr(&["builtin"]) {
                        t.markers.push(mark.to_owned());
                    }
                }
                "richcontent" => {
                    let value = c.text();
                    match c.attr(&["type"]).map(str::to_ascii_uppercase).as_deref() {
                        Some("NOTE" | "DETAILS") if !value.is_empty() => {
                            append_line(&mut t.notes, &value)
                        }
                        Some("NODE") if !value.is_empty() => t.title = value,
                        _ => (),
                    }
                }
                "font" => {
                    t.style.font_name = c.attr(&["name"]).map(str::to_owned);
                    t.style.font_size = c
                        .attr(&["size"])
                        .and_then(|s| s.parse::<f64>().ok())
                        .filter(|f| f.is_finite() && *f > 0.0);
                    if c.attr(&["bold"]).is_some() {
                        t.style.bold = Some(c.truth(&["bold"]));
                    }
                    if c.attr(&["italic"]).is_some() {
                        t.style.italic = Some(c.truth(&["italic"]));
                    }
                }
                "arrowlink" => {
                    if let Some(to) = c.attr(&["destination"]) {
                        self.arrows.push((
                            t.id.clone(),
                            to.to_owned(),
                            c.attr(&["color"]).map(str::to_owned),
                        ));
                    }
                }
                _ => (),
            }
        }
        Ok(t)
    }

    fn sheet(elements: &[&Element]) -> Result<Sheet> {
        let mut state = Self::default();
        let root = state.topic(elements[0])?;
        for &e in &elements[1..] {
            let t = state.topic(e)?;
            state.floating.push(t);
        }
        let mut sheet = imported_sheet("", root);
        sheet.floating = state.floating;
        for (src, raw, color) in state.arrows {
            if let Some(to) = state.original_ids.get(&raw) {
                let mut link = Relationship::new(src, to, "");
                link.line_color = color;
                sheet.relationships.push(link);
            }
        }
        Ok(sheet)
    }
}

fn freemind(doc: Element) -> Result<Workbook> {
    ensure!(doc.name == "map", "Expected <map> FreeMind root");
    let roots: Vec<_> = doc.children().filter(|e| e.name == "node").collect();
    ensure!(!roots.is_empty(), "FreeMind map contains no root node");
    if roots.len() == 1 && roots[0].attr(&["id"]) == Some("ID_WORKBOOK") {
        let sheets = roots[0]
            .children()
            .filter(|e| e.name == "node")
            .map(|e| FreeMindSheet::sheet(&[e]))
            .collect::<Result<Vec<_>>>()?;
        ensure!(!sheets.is_empty(), "FreeMind workbook has no sheets");
        Ok(Workbook::new(sheets))
    } else {
        Ok(Workbook::single_sheet(FreeMindSheet::sheet(&roots)?))
    }
}

fn plain_topic(line: &str) -> Topic {
    let mut text = line.trim();
    let (mut progress, rest) = match text.get(..4) {
        Some("[x] " | "[X] ") => (Some(100), &text[4..]),
        Some("[ ] ") => (Some(0), &text[4..]),
        _ => (None, text),
    };
    text = rest.trim();
    let mut tags = Vec::new();
    if let Some((prefix, suffix)) = text.strip_suffix(']').and_then(|s| s.rsplit_once(" [")) {
        tags = labels(suffix);
        if !tags.is_empty() {
            text = prefix.trim_end();
        }
    }
    let mut link = None;
    if let Some((prefix, url)) = text.strip_suffix('>').and_then(|s| s.rsplit_once(" <")) {
        if url.contains("://") || url.starts_with("mailto:") || url.starts_with("xmind:#") {
            link = Some(url.into());
            text = prefix.trim_end();
        }
    }
    if progress.is_some() {
        if let Some((prefix, n)) = text.strip_suffix("%)").and_then(|s| s.rsplit_once(" (")) {
            if let Ok(n) = n.trim().parse::<i32>() {
                progress = Some(n.clamp(0, 100));
                text = prefix.trim_end();
            }
        }
    }
    let mut t = Topic::new(text);
    t.labels = tags;
    t.link = link;
    t.task = progress.map(|progress| TaskInfo {
        progress,
        ..TaskInfo::default()
    });
    t
}

fn apply_detail(t: &mut Topic, line: &str) -> bool {
    let Some((key, value)) = line.split_once(':') else {
        return false;
    };
    let value = value.trim();
    match key.to_ascii_lowercase().as_str() {
        "note" => append_line(&mut t.notes, value),
        "callout" => append_line(t.callout.get_or_insert_with(String::new), value),
        "equation" => t.equation = Some(value.into()),
        "link" => t.link = Some(value.into()),
        "labels" => t.labels.extend(labels(value)),
        _ => return false,
    }
    true
}

fn close_topic(stack: &mut Vec<(usize, Topic)>, roots: &mut Vec<Topic>) {
    let (_, topic) = stack.pop().expect("caller checks stack");
    if let Some((_, p)) = stack.last_mut() {
        p.children.push(topic);
    } else {
        roots.push(topic);
    }
}

fn text_sheet(lines: &[&str], fallback: &str) -> Result<Option<Sheet>> {
    let Some(first) = lines.iter().position(|s| !s.trim().is_empty()) else {
        return Ok(None);
    };
    let mut lines = &lines[first..];
    let sheet_title = if lines.get(1).is_some_and(|s| {
        let v = s.trim();
        v.len() >= 3 && (v.bytes().all(|b| b == b'=') || v.bytes().all(|b| b == b'-'))
    }) {
        let title = Some(lines[0].trim());
        lines = &lines[2..];
        title
    } else {
        None
    };
    let uses_tabs = lines.iter().any(|s| s.starts_with('\t'));
    let mut roots = Vec::new();
    let mut stack: Vec<(usize, Topic)> = Vec::new();
    let mut unit = None;
    for &raw in lines {
        let title = raw.trim();
        if title.is_empty() {
            continue;
        }
        let (mut tabs, mut spaces) = (0, 0);
        for b in raw.bytes() {
            match b {
                b'\t' => tabs += 1,
                b' ' => spaces += 1,
                _ => break,
            }
        }
        if let Some((level, topic)) = stack.last_mut() {
            if apply_detail(topic, title) {
                continue;
            }
            if uses_tabs && spaces >= 2 && tabs == *level {
                append_line(&mut topic.notes, title);
                continue;
            }
        }
        let level = if tabs > 0 {
            tabs
        } else if spaces > 0 {
            (spaces / *unit.get_or_insert(spaces)).max(1)
        } else {
            0
        };
        while stack.last().is_some_and(|(previous, _)| *previous >= level) {
            close_topic(&mut stack, &mut roots);
        }
        ensure!(stack.len() < 256, "Outline nesting exceeds 256 levels");
        stack.push((level, plain_topic(title)));
    }
    while !stack.is_empty() {
        close_topic(&mut stack, &mut roots);
    }
    if roots.is_empty() {
        return Ok(sheet_title.map(|title| imported_sheet(title, Topic::new(title))));
    }
    let title = sheet_title.unwrap_or(fallback);
    if roots.len() > 1 && roots[0].children.is_empty() && sheet_title.is_none() {
        return Ok(Some(imported_sheet(
            title,
            Topic::with_children(title, roots),
        )));
    }
    let mut iter = roots.into_iter();
    let root = iter.next().expect("nonempty roots");
    let mut sheet = imported_sheet(sheet_title.unwrap_or(""), root);
    sheet.floating = iter.collect();
    Ok(Some(sheet))
}

fn plain_text(source: &str) -> Result<Workbook> {
    let normalized = source.replace("\r\n", "\n").replace('\r', "\n");
    let mut section = Vec::new();
    let mut sheets = Vec::new();
    let mut previous_blank = true;
    for line in normalized.lines() {
        let trimmed = line.trim();
        if previous_blank && trimmed.len() >= 20 && trimmed.bytes().all(|b| b == b'=') {
            if let Some(sheet) = text_sheet(&section, "Imported Outline")? {
                sheets.push(sheet);
            }
            section.clear();
        } else {
            section.push(line);
        }
        previous_blank = trimmed.is_empty();
    }
    if let Some(sheet) = text_sheet(&section, "Imported Outline")? {
        sheets.push(sheet);
    }
    if sheets.is_empty() {
        sheets.push(imported_sheet(
            "Imported Outline",
            Topic::new("Imported Outline"),
        ));
    }
    Ok(Workbook::new(sheets))
}
