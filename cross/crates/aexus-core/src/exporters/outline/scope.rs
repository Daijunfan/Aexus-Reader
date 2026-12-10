use super::{query_payloads, StudyOutline};
use crate::{
    db::{snapshot_study_workbook, AexusDatabase},
    models::{AexusDocument, Excerpt, StudySet},
};
use aexus_mind::{Topic, Workbook};
use anyhow::{ensure, Context, Result};
use serde_json::{json, Value};
use std::{
    collections::{BTreeSet, HashMap, HashSet},
    path::Path,
};

#[derive(Default)]
struct TopicInfo {
    aliases: Vec<String>,
    parents: Vec<String>,
    excerpts: HashSet<String>,
    documents: HashSet<String>,
}

fn aliases(t: &Topic) -> Vec<String> {
    let mut names = vec![t.id.clone()];
    names.extend(t.foreign_id.iter().cloned());
    if let Some(id) = t
        .extras
        .get("aexus.margin.legacyNodeID")
        .and_then(Value::as_str)
    {
        names.push(id.to_owned());
    }
    for old in t
        .extras
        .get("aexusMergedTopics")
        .and_then(Value::as_array)
        .into_iter()
        .flatten()
    {
        names.extend(
            [
                old["id"].as_str(),
                old["foreignID"].as_str(),
                old.pointer("/extras/aexus.margin.legacyNodeID")
                    .and_then(Value::as_str),
            ]
            .into_iter()
            .flatten()
            .map(str::to_owned),
        );
    }
    names
}

fn info(t: &Topic, parent: Option<&str>) -> TopicInfo {
    let details = t
        .extras
        .get("aexus.margin.nodeDetails")
        .unwrap_or(&Value::Null);
    let mut info = TopicInfo {
        aliases: aliases(t),
        ..Default::default()
    };
    info.parents.extend(
        parent
            .into_iter()
            .chain(details["childMindMapOwnerID"].as_str())
            .map(str::to_owned),
    );
    info.documents.extend(
        t.document_id()
            .into_iter()
            .chain(details["documentID"].as_str())
            .map(str::to_owned),
    );
    info.excerpts.extend(
        t.excerpt_id()
            .into_iter()
            .chain(details["excerptID"].as_str())
            .map(str::to_owned),
    );
    for vals in [
        t.extras.get("aexus.margin.excerptIDs"),
        t.extras.get("aexusMergedExcerptIDs"),
        t.extras.get("mergedExcerptIDs"),
        details.get("mergedExcerptIDs"),
    ]
    .into_iter()
    .flatten()
    {
        info.excerpts.extend(
            vals.as_array()
                .into_iter()
                .flatten()
                .filter_map(Value::as_str)
                .map(str::to_owned),
        );
    }
    for src in t
        .extras
        .get("aexusSources")
        .and_then(Value::as_array)
        .into_iter()
        .flatten()
    {
        info.documents
            .extend(src["documentID"].as_str().map(str::to_owned));
        info.excerpts
            .extend(src["excerptID"].as_str().map(str::to_owned));
    }
    info
}

struct Graph {
    topics: HashMap<String, TopicInfo>,
    aliases: HashMap<String, BTreeSet<String>>,
}

impl Graph {
    fn new(data: &StudyOutline) -> Result<Self> {
        let mut topics = HashMap::new();
        let mut aliases: HashMap<String, BTreeSet<String>> = HashMap::new();
        for sheet in &data.book.sheets {
            let mut todo: Vec<_> = std::iter::once(&sheet.root)
                .chain(&sheet.floating)
                .map(|t| (t, None))
                .collect();
            while let Some((t, parent)) = todo.pop() {
                let item = info(t, parent);
                for alias in &item.aliases {
                    aliases
                        .entry(alias.to_lowercase())
                        .or_default()
                        .insert(t.id.clone());
                }
                ensure!(
                    topics.insert(t.id.clone(), item).is_none(),
                    "duplicate topic id in the requested source: {}",
                    t.id
                );
                todo.extend(t.children.iter().map(|c| (c, Some(t.id.as_str()))));
            }
        }
        let mut graph = Self { topics, aliases };
        for e in &data.excerpts {
            if let Some(ids) = e
                .linked_node_id
                .as_ref()
                .and_then(|id| graph.aliases.get(&id.to_lowercase()))
            {
                for id in ids {
                    if let Some(item) = graph.topics.get_mut(id) {
                        item.excerpts.insert(e.id.clone());
                    }
                }
            }
        }
        let docs: HashMap<_, _> = data
            .excerpts
            .iter()
            .map(|e| (&e.id, &e.document_id))
            .collect();
        for item in graph.topics.values_mut() {
            for ex in &item.excerpts {
                if let Some(doc) = docs.get(ex) {
                    item.documents.insert((*doc).clone());
                }
            }
        }
        let groups: HashMap<_, _> = data
            .virtual_sources
            .iter()
            .map(|(eid, group, _)| (eid, group))
            .collect();
        let mut group_docs: HashMap<&String, HashSet<&String>> = HashMap::new();
        for (_, group, doc) in &data.virtual_sources {
            group_docs.entry(group).or_default().insert(doc);
        }
        for item in graph.topics.values_mut() {
            for eid in &item.excerpts {
                if let Some(related) = groups.get(eid).and_then(|group| group_docs.get(*group)) {
                    item.documents.extend(related.iter().map(|v| (*v).clone()));
                }
            }
        }
        Ok(graph)
    }
    fn resolve(&self, id: &str) -> Result<String> {
        let needle = id.trim().to_lowercase();
        ensure!(!needle.is_empty(), "empty topic selector");
        let matches = if let Some(ids) = self.aliases.get(&needle) {
            ids.clone()
        } else {
            self.aliases
                .iter()
                .filter(|(a, _)| a.starts_with(&needle))
                .flat_map(|(_, ids)| ids.iter().cloned())
                .collect()
        };
        ensure!(
            matches.len() == 1,
            "unknown or ambiguous topic selector: {id}"
        );
        Ok(matches.into_iter().next().unwrap())
    }
    fn ids(
        &self,
        doc: Option<&str>,
        root: Option<&str>,
        selected: &[String],
    ) -> Result<HashSet<String>> {
        let mut keep: HashSet<_> = self.topics.keys().cloned().collect();
        if let Some(root) = root {
            let root = self.resolve(root)?;
            let mut children: HashMap<String, Vec<&String>> = HashMap::new();
            for (id, info) in &self.topics {
                for parent in &info.parents {
                    if let Some(ids) = self.aliases.get(&parent.to_lowercase()) {
                        for p in ids {
                            children.entry(p.clone()).or_default().push(id);
                        }
                    }
                }
            }
            let mut branch = HashSet::new();
            let mut todo = vec![&root];
            while let Some(id) = todo.pop() {
                if branch.insert(id.clone()) {
                    if let Some(next) = children.get(id) {
                        todo.extend(next);
                    }
                }
            }
            keep = branch;
        }
        if !selected.is_empty() {
            let selected = selected
                .iter()
                .map(|s| self.resolve(s))
                .collect::<Result<HashSet<_>>>()?;
            keep.retain(|id| selected.contains(id));
        }
        if let Some(doc) = doc {
            keep.retain(|id| self.topics[id].documents.contains(doc));
        }
        if root.is_some() || !selected.is_empty() {
            ensure!(
                !keep.is_empty(),
                "requested topic selection is outside the export scope"
            );
        }
        Ok(keep)
    }
}

fn project(mut t: Topic, keep: &HashSet<String>, detached: &mut Vec<Topic>) -> Option<Topic> {
    if keep.contains(&t.id) {
        t.children = std::mem::take(&mut t.children)
            .into_iter()
            .filter_map(|c| project(c, keep, detached))
            .collect();
        // Undo archives may include retired topic subtrees. They are not visible outline content.
        t.extras.remove("aexusMergedTopics");
        Some(t)
    } else {
        for child in t.children {
            if let Some(root) = project(child, keep, detached) {
                detached.push(root);
            }
        }
        None
    }
}

fn referenced_resources(
    v: &Value,
    resources: &HashMap<String, String>,
    used: &mut HashSet<String>,
) {
    match v {
        Value::Object(obj) => {
            for val in obj.values() {
                referenced_resources(val, resources, used);
            }
        }
        Value::Array(list) => {
            for val in list {
                referenced_resources(val, resources, used);
            }
        }
        Value::String(s) => {
            let key = s.strip_prefix("xap:").unwrap_or(s).trim_start_matches('/');
            if resources.contains_key(key) {
                used.insert(key.into());
            }
        }
        _ => (),
    }
}

fn project_book(book: &mut Workbook, keep: &HashSet<String>) -> Result<()> {
    let mut sheets = Vec::new();
    for mut sheet in std::mem::take(&mut book.sheets) {
        let mut roots = Vec::new();
        for t in std::iter::once(sheet.root).chain(std::mem::take(&mut sheet.floating)) {
            let mut detached = Vec::new();
            if let Some(root) = project(t, keep, &mut detached) {
                roots.push(root);
            }
            roots.extend(detached);
        }
        let mut roots = roots.into_iter();
        let Some(first) = roots.next() else {
            continue;
        };
        sheet.root = first;
        sheet.floating = roots.collect();
        sheet
            .relationships
            .retain(|r| keep.contains(&r.source) && keep.contains(&r.target));
        sheet
            .boundaries
            .retain(|b| !b.topics.is_empty() && b.topics.iter().all(|id| keep.contains(id)));
        sheet
            .summaries
            .retain(|s| !s.topics.is_empty() && s.topics.iter().all(|id| keep.contains(id)));
        sheet.extras.clear();
        sheet.native_fields.clear();
        sheets.push(sheet);
    }
    book.sheets = sheets;
    let mut used = HashSet::new();
    for sheet in &book.sheets {
        referenced_resources(&serde_json::to_value(sheet)?, &book.resources, &mut used);
    }
    book.resources.retain(|name, _| used.contains(name));
    book.manifest.clear();
    book.native_fields.clear();
    let active = book
        .metadata
        .get("activeSheetId")
        .and_then(Value::as_str)
        .and_then(|id| {
            book.sheets
                .iter()
                .find(|s| s.id == id || s.foreign_id.as_deref() == Some(id))
        })
        .or(book.sheets.first())
        .map(|s| s.foreign_id.as_ref().unwrap_or(&s.id).clone());
    book.metadata.clear();
    if let Some(active) = active {
        book.metadata.insert("activeSheetId".into(), json!(active));
    }
    Ok(())
}

fn document_snapshot(db: &AexusDatabase, id: &str) -> Result<StudyOutline> {
    db.with_conn(|conn|{
        let tx=conn.transaction()?;
        let document:AexusDocument=query_payloads(&tx,"SELECT payload_json FROM documents WHERE id=? AND is_trashed=0",[id])?.pop().context("document not found")?;
        let excerpts:Vec<Excerpt>=query_payloads(&tx,"SELECT e.payload_json FROM excerpts e WHERE e.document_id=? AND
            (coalesce(e.study_set_id,'')='' OR EXISTS(SELECT 1 FROM study_sets s WHERE s.id=e.study_set_id AND s.is_trashed=0)) ORDER BY page_index,created_at,id",[id])?;
        let mut study=StudySet::new(&document.title,vec![document.id.clone()]);study.id=document.id.clone();
        let mut book=Workbook::new(Vec::new());book.sheets.clear();
        let studies:Vec<StudySet>=query_payloads(&tx,"SELECT s.payload_json FROM study_sets s WHERE s.is_trashed=0 AND (
              EXISTS(SELECT 1 FROM json_each(s.payload_json,'$.documentIDs') WHERE value=?1) OR
              EXISTS(SELECT 1 FROM excerpts e WHERE e.study_set_id=s.id AND e.document_id=?1) OR
              EXISTS(SELECT 1 FROM mindmap_nodes n WHERE n.study_set_id=s.id AND json_extract(n.payload_json,'$.documentID')=?1))
              ORDER BY s.title,s.id",[id])?;
        let virtual_sources=super::virtual_sources(&tx,None,Some(id))?;
        for study in studies {
            let w=snapshot_study_workbook(&tx,&study)?;
            // Identical resource names in different notebooks may have different content.
            let mut local=StudyOutline{study,book:w,documents:vec![document.clone()],excerpts:excerpts.clone(),virtual_sources:virtual_sources.clone()};
            let graph=Graph::new(&local)?;
            project_book(&mut local.book,&graph.ids(Some(id),None,&[])?)?;
            for (name,bytes) in local.book.resources {
                if let Some(old)=book.resources.get(&name){ensure!(old==&bytes,"ambiguous workbook resource {name}");}else{book.resources.insert(name,bytes);}
            }
            book.sheets.extend(local.book.sheets);
        }
        tx.commit()?;
        Ok(StudyOutline{study,book,documents:vec![document],excerpts,virtual_sources})
    })
}

fn snapshot(
    db: &AexusDatabase,
    study_id: &str,
    doc: Option<&str>,
    root: Option<&str>,
    selected: &[String],
) -> Result<StudyOutline> {
    let mut data = if study_id.is_empty() {
        document_snapshot(db, doc.context("missing study or document")?)?
    } else {
        StudyOutline::read(db, study_id)?
    };
    if doc.is_none() && root.is_none() && selected.is_empty() {
        return Ok(data);
    }
    if let Some(id) = doc {
        ensure!(
            data.documents.iter().any(|d| d.id == id),
            "document is not in the requested study"
        );
    }
    let graph = Graph::new(&data)?;
    let keep = graph.ids(doc, root, selected)?;
    let mut owners: HashSet<_> = keep
        .iter()
        .flat_map(|id| graph.topics[id].excerpts.iter().cloned())
        .collect();
    if let Some(target) = doc {
        let groups: HashSet<_> = data
            .virtual_sources
            .iter()
            .filter(|(eid, _, _)| owners.contains(eid))
            .map(|(_, group, _)| group)
            .collect();
        owners.extend(
            data.virtual_sources
                .iter()
                .filter(|(_, group, id)| id == target && groups.contains(group))
                .map(|(id, _, _)| id.clone()),
        );
    }
    data.excerpts.retain(|e| {
        doc.is_none_or(|d| e.document_id == d)
            && ((root.is_none() && selected.is_empty()) || owners.contains(&e.id))
    });
    let mut docs: HashSet<_> = keep
        .iter()
        .flat_map(|id| graph.topics[id].documents.iter().cloned())
        .collect();
    docs.extend(data.excerpts.iter().map(|e| e.document_id.clone()));
    docs.extend(doc.map(str::to_owned));
    data.documents
        .retain(|d| docs.contains(&d.id) && doc.is_none_or(|id| d.id == id));
    project_book(&mut data.book, &keep)?;
    let live_ids: HashSet<&str> = data.excerpts.iter().map(|e| e.id.as_str()).collect();
    let allowed_nodes: HashSet<&str> = keep
        .iter()
        .flat_map(|id| graph.topics[id].aliases.iter().map(String::as_str))
        .collect();
    for sheet in &mut data.book.sheets {
        let mut todo: Vec<_> = std::iter::once(&mut sheet.root)
            .chain(&mut sheet.floating)
            .collect();
        while let Some(t) = todo.pop() {
            if let Some(details) = t
                .extras
                .get_mut("aexus.margin.nodeDetails")
                .and_then(Value::as_object_mut)
            {
                for key in ["parentID", "childMindMapOwnerID"] {
                    if details
                        .get(key)
                        .and_then(Value::as_str)
                        .is_some_and(|old| !allowed_nodes.contains(old))
                    {
                        details.remove(key);
                    }
                }
                if doc.is_some() {
                    if details
                        .get("documentID")
                        .and_then(Value::as_str)
                        .is_some_and(|old| Some(old) != doc)
                    {
                        for key in ["documentID", "pageIndex", "highlightRect", "imagePath"] {
                            details.remove(key);
                        }
                    }
                    if details
                        .get("excerptID")
                        .and_then(Value::as_str)
                        .is_some_and(|old| !live_ids.contains(old))
                    {
                        details.remove("excerptID");
                    }
                    if let Some(a) = details
                        .get_mut("mergedExcerptIDs")
                        .and_then(Value::as_array_mut)
                    {
                        a.retain(|id| id.as_str().is_some_and(|s| live_ids.contains(s)));
                    }
                }
            }
            if let Some(target) = doc {
                if t.document_id().is_some_and(|s| s != target) {
                    for key in [
                        "aexusDocumentID",
                        "documentID",
                        "aexusPageIndex",
                        "pageIndex",
                    ] {
                        t.extras.remove(key);
                    }
                }
                for key in ["aexusExcerptID", "excerptID"] {
                    if t.extras
                        .get(key)
                        .and_then(Value::as_str)
                        .is_some_and(|s| !live_ids.contains(s))
                    {
                        t.extras.remove(key);
                    }
                }
                for key in [
                    "aexus.margin.excerptIDs",
                    "aexusMergedExcerptIDs",
                    "mergedExcerptIDs",
                ] {
                    if let Some(a) = t.extras.get_mut(key).and_then(Value::as_array_mut) {
                        a.retain(|v| v.as_str().is_some_and(|s| live_ids.contains(s)));
                    }
                }
                if let Some(a) = t
                    .extras
                    .get_mut("aexusSources")
                    .and_then(Value::as_array_mut)
                {
                    a.retain(|v| {
                        v["documentID"].as_str().is_none_or(|d| d == target)
                            && v["excerptID"].as_str().is_none_or(|s| live_ids.contains(s))
                    });
                }
                if t.excerpt_id().is_none() {
                    if let Some(e) = data.excerpts.iter().find(|e| {
                        graph.topics[&t.id].excerpts.contains(&e.id)
                            || (e.linked_node_id.as_deref().is_some_and(|owner| {
                                graph.topics[&t.id].aliases.iter().any(|a| a == owner)
                            }))
                    }) {
                        t.set_source_metadata(
                            Some(&e.id),
                            Some(&e.document_id),
                            Some(e.page_index),
                            t.color_index(),
                        );
                    }
                }
            }
            todo.extend(&mut t.children);
        }
    }
    Ok(data)
}

pub fn scoped_study_workbook(
    db: &AexusDatabase,
    study_id: &str,
    document_id: Option<&str>,
    root: Option<&str>,
    selected: &[String],
) -> Result<Workbook> {
    let data = snapshot(db, study_id, document_id, root, selected)?;
    ensure!(
        !data.book.sheets.is_empty(),
        "no workbook topic matches the source"
    );
    Ok(data.book)
}

pub fn export_study_outline_scoped(
    db: &AexusDatabase,
    study_id: &str,
    out: &Path,
    format: &str,
    document_id: Option<&str>,
    root: Option<&str>,
    selected: &[String],
) -> Result<Value> {
    ensure!(
        matches!(format, "markdown" | "obsidian" | "opml"),
        "unsupported outline format"
    );
    let data = snapshot(db, study_id, document_id, root, selected)?;
    let graph = Graph::new(&data)?;
    let nodes = graph.topics.len();
    let excerpts = data.excerpts.len();
    let mut report = json!({"format":format,"studySetID":data.study.id,"studySetTitle":data.study.title,"outputPath":out,"nodeCount":nodes,"excerptCount":excerpts,
        "itemCount":if format=="opml"{nodes}else{nodes+excerpts}});
    if format == "opml" {
        data.protect_output(db, out)?;
        super::super::opml::write(data, out)?;
    } else {
        super::super::markdown::write(db, data, out, format == "obsidian")?;
    }
    report["byteSize"] = json!(std::fs::metadata(out)?.len());
    Ok(report)
}

pub fn export_study_outline_configured(
    db: &AexusDatabase,
    study_id: &str,
    out: &Path,
    format: &str,
    root: Option<&str>,
    options: &Value,
) -> Result<String> {
    use super::super::{markdown, opml};
    ensure!(
        matches!(format, "markdown" | "obsidian" | "opml"),
        "unsupported outline format"
    );
    let mut input = if options.is_null() {
        json!({})
    } else {
        options.clone()
    };
    let fields = input
        .as_object_mut()
        .context("outline options must be an object")?;
    let data = snapshot(db, study_id, None, root, &[])?;
    if format == "opml" {
        data.protect_output(db, out)?;
        opml::write_configured(data, out, serde_json::from_value(input)?)?;
    } else {
        if format == "obsidian" {
            fields.entry("useObsidianWikilinks").or_insert(json!(true));
            fields
                .entry("renderClozeAsHighlight")
                .or_insert(json!(true));
        }
        markdown::write_configured(db, data, out, serde_json::from_value(input)?)?;
    }
    Ok(out
        .to_str()
        .context("output path is not valid Unicode")?
        .into())
}
