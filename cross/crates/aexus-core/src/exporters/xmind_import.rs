//! Give the imported graph its own identities. Excerpt and document locators refer to
//! separately owned records and deliberately never participate in this mapping.
use super::package::Destination;
use crate::db::{write_study, write_workbook, AexusDatabase};
use crate::models::StudySet;
use aexus_mind::Workbook;
use anyhow::{ensure, Context, Result};
use serde_json::{json, Value};
use std::collections::{HashMap, HashSet};
use uuid::Uuid;

const LEGACY: &str = "aexus.margin.legacyNodeID";
const DETAILS: &str = "aexus.margin.nodeDetails";
const READ_BASE: &str = "aexus.margin.richCardReadBase";
const FRAME: &str = "aexus.margin.legacyFrameID";
const LINK: &str = "aexus.margin.legacyLinkID";
const GROUPS: [(&str, Kind); 3] = [
    ("relationships", Kind::Link),
    ("boundaries", Kind::Frame),
    ("summaries", Kind::Summary),
];

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
enum Kind {
    Topic,
    Sheet,
    Frame,
    Link,
    Summary,
    Auxiliary,
}

#[derive(Default)]
struct ImportIds {
    keys: HashMap<String, (Kind, String)>,
    documents: Vec<String>,
    seen_documents: HashSet<String>,
}

fn items(v: &Value) -> &[Value] {
    v.as_array().map_or(&[], Vec::as_slice)
}
fn entries_mut<'a>(v: &'a mut Value, key: &str) -> &'a mut [Value] {
    v.get_mut(key)
        .and_then(Value::as_array_mut)
        .map_or(&mut [], Vec::as_mut_slice)
}
fn fresh() -> String {
    Uuid::new_v4().to_string().to_uppercase()
}
fn id(v: &Value) -> Result<&str> {
    v["id"]
        .as_str()
        .filter(|s| !s.is_empty())
        .context("导入图对象缺少标识")
}

impl ImportIds {
    fn define(&mut self, record: &Value, kind: Kind, aliases: &[&Value]) -> Result<()> {
        let key = id(record)?;
        let next = fresh();
        for alias in std::iter::once(key).chain(
            aliases
                .iter()
                .filter_map(|v| v.as_str())
                .filter(|s| !s.is_empty()),
        ) {
            let entry = self
                .keys
                .entry(alias.to_owned())
                .or_insert_with(|| (kind, next.clone()));
            ensure!(
                entry.1 == next,
                "导入图包含重复或冲突的 {kind:?} 标识 {alias}"
            );
        }
        Ok(())
    }

    fn document(&mut self, v: &Value) {
        if let Some(key) = v.as_str().filter(|key| !key.is_empty()) {
            if self.seen_documents.insert(key.into()) {
                self.documents.push(key.into());
            }
        }
    }

    fn collect_topic(&mut self, t: &Value) -> Result<()> {
        let ex = &t["extras"];
        self.define(
            t,
            Kind::Topic,
            &[
                &t["foreignID"],
                &ex["id"],
                &ex[LEGACY],
                &ex["aexusLegacyNodeID"],
                &ex[DETAILS]["id"],
            ],
        )?;
        self.document(&ex["aexusDocumentID"]);
        self.document(&ex["documentID"]);
        self.document(&ex[DETAILS]["documentID"]);
        for src in items(&ex["aexusSources"]) {
            self.document(&src["documentID"]);
            self.document(&src["aexusDocumentID"]);
        }
        for child in items(&t["children"])
            .iter()
            .chain(items(&ex["aexusMergedTopics"]))
        {
            self.collect_topic(child)?;
        }
        for link in items(&ex["aexusMergedRelationships"]) {
            self.define(link, Kind::Link, &[&link[LINK]])?;
        }
        // These are real extra XMind topics (summary nodes and callouts). Attached
        // children above already have typed definitions and only leave ID stubs here.
        for group in ["summary", "callout"] {
            for raw in items(&ex["children"][group])
                .iter()
                .filter(|v| v["id"].is_string())
            {
                self.define(raw, Kind::Auxiliary, &[])?;
            }
        }
        Ok(())
    }

    fn collect(&mut self, book: &Value) -> Result<()> {
        for sheet in items(&book["sheets"]) {
            self.define(
                sheet,
                Kind::Sheet,
                &[&sheet["foreignID"], &sheet["extras"]["id"]],
            )?;
            self.collect_topic(&sheet["root"])?;
            for t in items(&sheet["floating"]) {
                self.collect_topic(t)?;
            }
            for (group, kind) in GROUPS {
                for record in items(&sheet[group]) {
                    let row = match kind {
                        Kind::Frame => FRAME,
                        Kind::Link => LINK,
                        _ => "",
                    };
                    self.define(record, kind, &[&record[row]])?;
                }
            }
        }
        Ok(())
    }

    fn lookup(&self, key: &str, kind: Kind) -> Option<&str> {
        self.keys
            .get(key)
            .filter(|(k, _)| *k == kind)
            .map(|(_, v)| v.as_str())
    }

    fn field(&self, value: &mut Value, key: &str, kind: Kind, required: bool) -> Result<()> {
        let Some(slot) = value.get_mut(key) else {
            return Ok(());
        };
        if let Some(old) = slot.as_str() {
            if let Some(new) = self.lookup(old, kind) {
                *slot = json!(new);
            } else {
                ensure!(!required, "导入图包含未解析的内部引用 {key}={old}");
            }
        } else if let Some(array) = slot.as_array_mut() {
            for v in array {
                let old = v.as_str().context("图成员标识类型无效")?;
                if let Some(new) = self.lookup(old, kind) {
                    *v = json!(new);
                } else {
                    ensure!(!required, "导入图包含未解析的内部成员 {key}={old}");
                }
            }
        }
        Ok(())
    }

    fn local_link(&self, v: &mut Value, key: &str) {
        if let Some(slot) = v.get_mut(key) {
            if let Some(new) = slot
                .as_str()
                .and_then(|s| s.strip_prefix("xmind:#"))
                .and_then(|old| {
                    self.lookup(old, Kind::Topic)
                        .or_else(|| self.lookup(old, Kind::Sheet))
                })
            {
                *slot = json!(format!("xmind:#{new}"));
            }
        }
    }

    fn record(&self, row: &mut Value, kind: Kind, strict: bool) -> Result<()> {
        self.field(row, "id", kind, strict)?;
        for key in [
            "source",
            "target",
            "end1Id",
            "end2Id",
            "topics",
            "nodeIDs",
            "sourceNodeID",
            "targetNodeID",
            "childMindMapOwnerID",
        ] {
            self.field(row, key, Kind::Topic, strict)?;
        }
        self.field(row, "topicId", Kind::Auxiliary, false)?;
        let alias = match kind {
            Kind::Frame => Some(FRAME),
            Kind::Link => Some(LINK),
            _ => None,
        };
        if let Some(key) = alias {
            self.field(row, key, kind, strict)?;
            if let Some(fields) = row.pointer_mut("/aexus/nativeFields") {
                self.field(fields, key, kind, false)?;
            }
        }
        Ok(())
    }

    fn raw_groups(&self, v: &mut Value) -> Result<()> {
        for (key, kind) in GROUPS {
            for row in entries_mut(v, key) {
                self.record(row, kind, false)?;
            }
        }
        Ok(())
    }

    fn topic(&self, t: &mut Value, study: &str) -> Result<()> {
        self.field(t, "id", Kind::Topic, true)?;
        self.field(t, "foreignID", Kind::Topic, true)?;
        self.local_link(t, "link");
        if let Some(ex) = t.get_mut("extras") {
            self.field(ex, "id", Kind::Topic, true)?;
            self.field(ex, LEGACY, Kind::Topic, true)?;
            self.field(ex, "aexusLegacyNodeID", Kind::Topic, true)?;
            self.local_link(ex, "href");
            if let Some(v) = ex.get_mut("aexus") {
                self.field(v, "localTopicId", Kind::Topic, false)?;
            }
            if let Some(object) = ex.as_object_mut() {
                object.remove(READ_BASE);
            }
            if let Some(row) = ex.get_mut(DETAILS) {
                ensure!(row.is_object(), "导入富卡详情类型无效");
                row["studySetID"] = json!(study);
                self.field(row, "id", Kind::Topic, true)?;
                for key in ["parentID", "childMindMapOwnerID", "linkedNodeIDs"] {
                    self.field(row, key, Kind::Topic, true)?;
                }
                if let Some(obj) = row.as_object_mut() {
                    obj.remove(READ_BASE);
                }
                // The new rich card owns its embedded comments. Their bodies and media
                // locators can contain arbitrary IDs or URLs and are carried verbatim.
                for block in entries_mut(row, "comments") {
                    if block["id"].is_string() {
                        block["id"] = json!(fresh());
                    }
                }
            }
            for src in entries_mut(ex, "aexusSources") {
                // A citation explicitly pointing to another study keeps that study's topic.
                if src.get("studySetID").and_then(Value::as_str).is_none()
                    && src
                        .get("sourceStudySetID")
                        .and_then(Value::as_str)
                        .is_none()
                {
                    self.field(src, "topicID", Kind::Topic, false)?;
                }
            }
            self.raw_groups(ex)?;
            for link in entries_mut(ex, "aexusMergedRelationships") {
                self.record(link, Kind::Link, true)?;
            }
            if let Some(ch) = ex.get_mut("children") {
                for row in entries_mut(ch, "attached") {
                    self.field(row, "id", Kind::Topic, false)?;
                }
                for group in ["summary", "callout"] {
                    for row in entries_mut(ch, group) {
                        self.field(row, "id", Kind::Auxiliary, false)?;
                    }
                }
            }
            for archive in entries_mut(ex, "aexusMergedTopics") {
                self.topic(archive, study)?;
            }
        }
        for child in entries_mut(t, "children") {
            self.topic(child, study)?;
        }
        Ok(())
    }

    fn sheet(&self, sheet: &mut Value, study: &str) -> Result<()> {
        self.field(sheet, "id", Kind::Sheet, true)?;
        self.field(sheet, "foreignID", Kind::Sheet, true)?;
        self.topic(&mut sheet["root"], study)?;
        for t in entries_mut(sheet, "floating") {
            self.topic(t, study)?;
        }
        for (key, kind) in GROUPS {
            for row in entries_mut(sheet, key) {
                self.record(row, kind, true)?;
            }
        }
        if let Some(ex) = sheet.get_mut("extras") {
            self.field(ex, "id", Kind::Sheet, true)?;
            self.field(ex, "aexus.margin.childMapID", Kind::Topic, true)?;
            self.raw_groups(ex)?;
            if let Some(app) = ex.get_mut("aexus") {
                self.field(app, "localSheetId", Kind::Sheet, false)?;
                self.raw_groups(app)?;
                if let Some(archive) = app.get_mut("crossAnnotationOrigins") {
                    for (key, kind) in [
                        ("boundaries", Kind::Frame),
                        ("summaries", Kind::Summary),
                        ("summaryChildren", Kind::Auxiliary),
                    ] {
                        if let Some(map) = archive.get_mut(key).and_then(Value::as_object_mut) {
                            for (old, mut row) in std::mem::take(map) {
                                self.record(&mut row, kind, false)?;
                                let new = self.lookup(&old, kind).unwrap_or(&old).to_owned();
                                ensure!(map.insert(new, row).is_none(), "重复的图批注来源");
                            }
                        }
                    }
                }
            }
        }
        Ok(())
    }
}

pub(super) fn import(db: &AexusDatabase, book: Workbook, title: String) -> Result<StudySet> {
    import_with_options(db, book, title, Destination::default())
}

pub(super) fn import_with_options(
    db: &AexusDatabase,
    mut book: Workbook,
    title: String,
    destination: Destination<'_>,
) -> Result<StudySet> {
    let mut study = StudySet::new(destination.title.unwrap_or(&title), Vec::new());
    study.folder_id = destination.folder.map(str::to_owned);
    let resources = std::mem::take(&mut book.resources);
    let manifest = std::mem::take(&mut book.manifest);
    let mut value = serde_json::to_value(book)?;
    let mut ids = ImportIds::default();
    ids.collect(&value)?;
    for sheet in entries_mut(&mut value, "sheets") {
        ids.sheet(sheet, &study.id)?;
    }
    if let Some(meta) = value.get_mut("metadata") {
        for key in ["activeSheetId", "activeSheetID"] {
            ids.field(meta, key, Kind::Sheet, false)?;
        }
    }
    let mut book: Workbook = serde_json::from_value(value)?;
    book.resources = resources;
    book.manifest = manifest;
    db.with_transaction(|conn| {
        destination.validate(conn)?;
        for key in &ids.documents {
            if conn.query_row(
                "SELECT EXISTS(SELECT 1 FROM documents WHERE id=? AND is_trashed=0)",
                [key],
                |r| r.get::<_, bool>(0),
            )? {
                study.document_ids.push(key.clone());
            }
        }
        study.active_document_id = study.document_ids.first().cloned();
        write_study(conn, &study)?;
        write_workbook(conn, &study.id, &book, Some(0))?;
        Ok(())
    })?;
    Ok(study)
}

#[cfg(test)]
mod tests;
