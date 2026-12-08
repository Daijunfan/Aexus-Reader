use super::outline::{write_file, StudyOutline};
use crate::{db::AexusDatabase, models::Excerpt};
use aexus_mind::{outline_import::export_opml_with_context, Topic};
use anyhow::{ensure, Result};
use serde_json::{json, Value};
use std::{
    collections::{BTreeMap, BTreeSet, HashMap},
    path::Path,
};

fn clean(s: &str) -> String {
    s.replace("\r\n", "\n")
        .replace('\r', "\n")
        .trim()
        .to_owned()
}
#[derive(Clone, Copy, PartialEq, serde::Deserialize)]
#[serde(default, rename_all = "camelCase", deny_unknown_fields)]
pub(super) struct Options {
    include_excerpt_body_in_note: bool,
    include_comments_in_note: bool,
    include_page_citations: bool,
    include_color_and_metadata_attrs: bool,
}
impl Default for Options {
    fn default() -> Self {
        Self {
            include_excerpt_body_in_note: true,
            include_comments_in_note: true,
            include_page_citations: true,
            include_color_and_metadata_attrs: true,
        }
    }
}

struct Sources<'a> {
    options: Options,
    docs: BTreeMap<&'a str, &'a str>,
    excerpts: BTreeMap<&'a str, &'a Excerpt>,
}
impl Sources<'_> {
    fn topic(
        &self,
        t: &mut Topic,
        notes: &mut HashMap<String, String>,
        titles: &mut HashMap<String, String>,
        depth: usize,
    ) -> Result<()> {
        ensure!(depth <= 250, "OPML 主题嵌套层级超出限制");
        let details = t
            .extras
            .get("aexus.margin.nodeDetails")
            .unwrap_or(&Value::Null);
        let mut linked = Vec::new();
        let mut known = BTreeSet::new();
        for id in t
            .excerpt_id()
            .into_iter()
            .chain(
                t.extras
                    .get("aexus.margin.excerptIDs")
                    .and_then(Value::as_array)
                    .into_iter()
                    .flatten()
                    .filter_map(Value::as_str),
            )
            .chain(
                details["mergedExcerptIDs"]
                    .as_array()
                    .into_iter()
                    .flatten()
                    .filter_map(Value::as_str),
            )
        {
            if known.insert(id) {
                if let Some(ex) = self.excerpts.get(id) {
                    linked.push(*ex);
                }
            }
        }
        let first = linked.first().copied();
        let page = t.page_index().or_else(|| first.map(|x| x.page_index));
        let doc = t
            .document_id()
            .or_else(|| first.map(|x| x.document_id.as_str()));
        let mut bodies = Vec::new();
        for e in &linked {
            let mut body = clean(&e.effective_cloze_markup());
            if body.is_empty() {
                body = clean(e.ocr_text.as_deref().unwrap_or_default());
            }
            if !body.is_empty() && !bodies.contains(&body) {
                bodies.push(body);
            }
        }
        if bodies.is_empty() {
            let body = clean(details["bodyText"].as_str().unwrap_or(""));
            if !body.is_empty() {
                bodies.push(body);
            }
        }
        let mut comments = Vec::new();
        let mut seen = BTreeSet::new();
        for c in details["comments"].as_array().into_iter().flatten() {
            let text = clean(c["content"].as_str().unwrap_or(""));
            let line = match c["kind"].as_str().unwrap_or("plainText") {
                "latex" if !text.is_empty() => {
                    let expr = text
                        .strip_prefix("$$")
                        .and_then(|s| s.strip_suffix("$$"))
                        .unwrap_or(&text)
                        .trim();
                    ["$$", expr, "$$"].concat()
                }
                "image" => c["imagePath"]
                    .as_str()
                    .and_then(|p| p.rsplit(['\\', '/']).next())
                    .filter(|s| !s.is_empty())
                    .map(|s| format!("[图片: {s}]"))
                    .unwrap_or_default(),
                "drawing" => {
                    let n = c["drawingStrokes"].as_array().map_or(0, Vec::len);
                    if n == 0 {
                        String::new()
                    } else {
                        format!("[手绘批注 {n} 笔]")
                    }
                }
                _ if !text.is_empty() => format!("[批注] {}", text.replace('\n', "\n  ")),
                _ => String::new(),
            };
            if !line.is_empty() {
                comments.push(line);
            }
            seen.insert(text);
        }
        for c in linked
            .iter()
            .filter_map(|e| e.comment_text.as_deref())
            .map(clean)
        {
            if !c.is_empty() && seen.insert(c.clone()) {
                comments.push(format!("[批注] {}", c.replace('\n', "\n  ")));
            }
        }
        let title = if !t.title.trim().is_empty() {
            t.title.clone()
        } else {
            let summary = bodies
                .first()
                .or_else(|| comments.first())
                .or_else(|| (!t.notes.is_empty()).then_some(&t.notes));
            if let Some(s) = summary {
                s.chars().take(120).collect::<String>().replace('\n', " ")
            } else {
                let label = if details["imagePath"].as_str().is_some_and(|s| !s.is_empty()) {
                    "插图摘录"
                } else if page.is_some() {
                    "页码卡片"
                } else {
                    "空白卡片"
                };
                page.map(|p| format!("{label} · P.{}", i64::from(p) + 1))
                    .unwrap_or_else(|| label.into())
            }
        };
        let mut note = Vec::new();
        bodies.retain(|s| s != &title);
        let raw_notes = clean(&t.notes);
        let projected = details.get("bodyText").is_some() && {
            let mut parts = vec![details["bodyText"].as_str().unwrap_or("").to_owned()];
            for c in details["comments"].as_array().into_iter().flatten() {
                if let Some(s) = c["content"].as_str().filter(|s| !s.is_empty()) {
                    parts.push(if c["kind"] == "latex" {
                        ["$", s, "$"].concat()
                    } else {
                        s.into()
                    });
                }
            }
            parts.retain(|s| !s.is_empty());
            raw_notes == clean(&parts.join("\n\n"))
        };
        if self.options.include_excerpt_body_in_note && !bodies.is_empty() {
            note.push(bodies.join("\n---\n"));
        }
        if self.options.include_excerpt_body_in_note
            && !raw_notes.is_empty()
            && !projected
            && !note.contains(&raw_notes)
            && !bodies.contains(&raw_notes)
        {
            note.push(raw_notes);
        }
        if self.options.include_comments_in_note && !comments.is_empty() {
            note.push(comments.join("\n"));
        }
        if let Some(p) = page.filter(|_| self.options.include_page_citations) {
            let book = doc
                .and_then(|id| self.docs.get(id).copied())
                .unwrap_or("原文档");
            note.push(format!("来源：{book} · 第 {} 页", i64::from(p) + 1));
        }
        if !t.labels.is_empty() {
            note.push(
                t.labels
                    .iter()
                    .map(|s| {
                        if s.starts_with('#') {
                            s.clone()
                        } else {
                            format!("#{s}")
                        }
                    })
                    .collect::<Vec<_>>()
                    .join(" "),
            );
        }
        let rendered = note.join("\n\n");
        if rendered != t.notes {
            notes.insert(t.id.clone(), rendered);
        }
        if title != t.title {
            titles.insert(t.id.clone(), title);
        }
        if let Some(e) = first {
            if t.document_id().is_none() {
                t.extras
                    .insert("aexusDocumentID".into(), json!(e.document_id));
            }
            if t.page_index().is_none() {
                t.extras
                    .insert("aexusPageIndex".into(), json!(e.page_index));
            }
            if t.color_index().is_none() {
                t.extras
                    .insert("aexusColorIndex".into(), json!(e.color_index.clamp(0, 15)));
            }
        }
        for child in &mut t.children {
            self.topic(child, notes, titles, depth + 1)?;
        }
        Ok(())
    }
}
pub(super) fn export(db: &AexusDatabase, id: &str, out_path: &Path) -> Result<()> {
    let data = StudyOutline::read(db, id)?;
    data.protect_output(db, out_path)?;
    write(data, out_path)
}

pub(super) fn write(snapshot: StudyOutline, out_path: &Path) -> Result<()> {
    write_configured(snapshot, out_path, Options::default())
}
pub(super) fn write_configured(
    mut snapshot: StudyOutline,
    out_path: &Path,
    options: Options,
) -> Result<()> {
    if snapshot.book.sheets.is_empty() {
        let title = quick_xml::escape::escape(snapshot.study.title.as_str());
        let xml=format!("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<opml version=\"2.0\"><head><title>{title}</title></head><body/></opml>\n");
        return write_file(out_path, xml.as_bytes());
    }
    let sources = Sources {
        options,
        docs: snapshot
            .documents
            .iter()
            .map(|d| (d.id.as_str(), d.title.as_str()))
            .collect(),
        excerpts: snapshot
            .excerpts
            .iter()
            .map(|e| (e.id.as_str(), e))
            .collect(),
    };
    let mut notes = HashMap::new();
    let mut titles = HashMap::new();
    for sheet in &mut snapshot.book.sheets {
        sources.topic(&mut sheet.root, &mut notes, &mut titles, 0)?;
        for topic in &mut sheet.floating {
            sources.topic(topic, &mut notes, &mut titles, 0)?;
        }
    }
    // When any native option omits data, do not put it back in opaque round-trip attributes.
    let xml = if options == Options::default() {
        export_opml_with_context(&snapshot.book, &notes, &snapshot.study.title, &titles)?
    } else {
        filtered_xml(
            &snapshot,
            &notes,
            &titles,
            options.include_color_and_metadata_attrs,
        )?
    };
    write_file(out_path, xml.as_bytes())
}

fn filtered_xml(
    snapshot: &StudyOutline,
    notes: &HashMap<String, String>,
    titles: &HashMap<String, String>,
    metadata: bool,
) -> Result<String> {
    use std::fmt::Write;
    fn attr(out: &mut String, key: &str, value: &str) -> std::fmt::Result {
        let escaped = quick_xml::escape::escape(value)
            .replace('\n', "&#10;")
            .replace('\r', "&#13;")
            .replace('\t', "&#9;");
        write!(out, " {key}=\"{escaped}\"")
    }
    enum Item<'a> {
        Topic(&'a Topic),
        End,
    }
    let mut out = String::from(
        "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<opml version=\"2.0\"><head><title>",
    );
    out.push_str(&quick_xml::escape::escape(snapshot.study.title.as_str()));
    out.push_str("</title></head><body>\n");
    for sheet in &snapshot.book.sheets {
        let mut work: Vec<_> = std::iter::once(&sheet.root)
            .chain(&sheet.floating)
            .rev()
            .map(Item::Topic)
            .collect();
        while let Some(item) = work.pop() {
            let Item::Topic(t) = item else {
                out.push_str("</outline>\n");
                continue;
            };
            out.push_str("<outline");
            attr(&mut out, "text", titles.get(&t.id).unwrap_or(&t.title))?;
            let body = notes.get(&t.id).unwrap_or(&t.notes);
            if !body.is_empty() {
                attr(&mut out, "_note", body)?;
            }
            if metadata {
                let color = t.color_index().unwrap_or(0).clamp(0, 15);
                attr(&mut out, "colorIndex", &color.to_string())?;
                attr(
                    &mut out,
                    "colorHex",
                    crate::tokens::highlight_palette()[color as usize].base,
                )?;
                if t.collapsed {
                    attr(&mut out, "collapsed", "true")?;
                }
                if let Some(page) = t.page_index() {
                    attr(&mut out, "pageIndex", &page.to_string())?;
                }
                if let Some(doc) = t.document_id() {
                    attr(&mut out, "documentID", doc)?;
                }
                if !t.labels.is_empty() {
                    attr(&mut out, "tags", &t.labels.join(","))?;
                }
                attr(
                    &mut out,
                    "nodeID",
                    t.extras
                        .get("aexus.margin.legacyNodeID")
                        .and_then(Value::as_str)
                        .unwrap_or(&t.id),
                )?;
            }
            if t.children.is_empty() {
                out.push_str("/>\n");
            } else {
                out.push_str(">\n");
                work.push(Item::End);
                work.extend(t.children.iter().rev().map(Item::Topic));
            }
        }
    }
    out.push_str("</body></opml>\n");
    Ok(out)
}
