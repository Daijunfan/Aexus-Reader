use super::graph_dispatch::{id_prefix, matching_topic, TopicMatch};
use aexus_core::{
    db::{snapshot_study_workbook, write_workbook},
    models::{now_millis, Excerpt, StudySet},
    tokens::highlight_palette,
    AexusDatabase,
};
use aexus_mind::{Sheet, Topic, Workbook};
use anyhow::{bail, ensure, Context, Result};
use clap::Args;
use rusqlite::{params, Connection, OptionalExtension};
use serde_json::{json, Value};
use std::collections::{BTreeMap, HashSet};

const DETAILS: &str = "aexus.margin.nodeDetails";
const LEGACY: &str = "aexus.margin.legacyNodeID";
const IDS: &str = "aexus.margin.excerptIDs";

#[derive(Args)]
pub(super) struct MergeArgs {
    /// Source excerpt IDs or unique prefixes. Comma-separated IDs are accepted.
    #[arg(value_delimiter = ',')]
    ids: Vec<String>,
    #[arg(long, aliases = ["from", "sources", "ids"], value_delimiter = ',')]
    excerpts: Vec<String>,
    #[arg(long, aliases = ["node", "target-node"])]
    into_node: Option<String>,
    #[arg(long, alias = "studyset-id")]
    studyset: Option<String>,
    #[arg(long)]
    title: Option<String>,
    #[arg(long, short = 'c')]
    color: Option<String>,
    #[arg(long, alias = "keep-sources")]
    keep_nodes: bool,
}

fn push_unique<T: PartialEq>(items: &mut Vec<T>, item: T) {
    if !items.contains(&item) {
        items.push(item);
    }
}

pub(super) fn color(raw: &str) -> Result<i32> {
    let s = raw.trim();
    let found = highlight_palette().iter().find(|swatch| {
        Some(swatch.index) == s.parse::<i32>().ok()
            || s.eq_ignore_ascii_case(swatch.english_name)
            || s == swatch.name
            || s.eq_ignore_ascii_case(swatch.base)
    });
    Ok(found
        .context("unknown highlight color; expected 0..15 or a swatch name")?
        .index)
}

pub(super) fn objects(value: Option<&Value>) -> Vec<Value> {
    value.and_then(Value::as_array).cloned().unwrap_or_default()
}

pub(super) fn strings(value: Option<&Value>) -> Vec<String> {
    value
        .and_then(Value::as_array)
        .into_iter()
        .flatten()
        .filter_map(|v| v.as_str().map(str::to_owned))
        .collect()
}

pub(super) fn row_key(topic: &Topic) -> &str {
    topic
        .extras
        .get(LEGACY)
        .and_then(Value::as_str)
        .unwrap_or(&topic.id)
}

pub(super) fn aliases(topic: &Topic) -> impl Iterator<Item = &str> {
    [
        Some(topic.id.as_str()),
        topic.foreign_id.as_deref(),
        Some(row_key(topic)),
    ]
    .into_iter()
    .flatten()
}

pub(super) fn locate(
    book: &Workbook,
    token: &str,
    prefix: bool,
) -> Result<Option<(usize, String)>> {
    let token = token.trim();
    ensure!(!token.is_empty(), "empty node selector");
    let hit = matching_topic(book, |topic| {
        if aliases(topic).any(|id| id.eq_ignore_ascii_case(token)) {
            Some(0)
        } else if prefix && topic.title == token {
            Some(1)
        } else if prefix && aliases(topic).any(|id| id_prefix(id, token)) {
            Some(2)
        } else {
            None
        }
    });
    match hit {
        TopicMatch::Missing => Ok(None),
        TopicMatch::Unique(sheet, topic) => Ok(Some((sheet, topic.id.clone()))),
        TopicMatch::Ambiguous(_) => bail!("ambiguous node {token:?}"),
    }
}

pub(super) fn resolve_study(c: &Connection, token: &str) -> Result<String> {
    let mut s = c.prepare(
        "SELECT id FROM study_sets WHERE is_trashed=0 AND
        (substr(id,1,length(?1))=?1 COLLATE NOCASE OR title=?1 COLLATE NOCASE)
        ORDER BY CASE WHEN id=?1 COLLATE NOCASE THEN 0 ELSE 1 END LIMIT 2",
    )?;
    let ids = s
        .query_map([token.trim()], |r| r.get::<_, String>(0))?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    let id = ids.first().context("study not found")?;
    ensure!(
        ids.len() == 1 || id.eq_ignore_ascii_case(token),
        "ambiguous study {token:?}"
    );
    Ok(id.clone())
}

pub(super) fn excerpt(c: &Connection, token: &str, study: Option<&str>) -> Result<Option<Excerpt>> {
    let token = token.trim();
    ensure!(!token.is_empty(), "empty excerpt selector");
    let mut q = c.prepare(
        "SELECT payload_json FROM excerpts WHERE (?2 IS NULL OR study_set_id=?2)
        AND substr(id,1,length(?1))=?1 COLLATE NOCASE
        ORDER BY CASE WHEN id=?1 COLLATE NOCASE THEN 0 ELSE 1 END LIMIT 2",
    )?;
    let rows = q
        .query_map(params![token, study], |r| r.get::<_, String>(0))?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    let Some(first) = rows.first() else {
        return Ok(None);
    };
    let ex: Excerpt = serde_json::from_str(first)?;
    ensure!(
        rows.len() == 1 || ex.id.eq_ignore_ascii_case(token),
        "ambiguous excerpt {token:?}"
    );
    Ok(Some(ex))
}

pub(super) fn source_id(v: &Value) -> Option<&str> {
    v.get("excerptID")
        .or_else(|| v.get("aexusExcerptID"))
        .and_then(Value::as_str)
}

pub(super) fn source_ids(t: &Topic) -> Vec<String> {
    let mut ids = Vec::new();
    if let Some(id) = t.excerpt_id() {
        ids.push(id.to_owned());
    }
    for key in [IDS, "aexusMergedExcerptIDs", "mergedExcerptIDs"] {
        for id in strings(t.extras.get(key)) {
            push_unique(&mut ids, id);
        }
    }
    for v in objects(t.extras.get("aexusSources")) {
        if let Some(id) = source_id(&v) {
            push_unique(&mut ids, id.to_owned());
        }
    }
    ids
}

pub(super) type Captures = BTreeMap<String, (Excerpt, Value)>;
pub(super) fn all_captures(c: &Connection, study: &str) -> Result<Captures> {
    let mut q =
        c.prepare("SELECT payload_json FROM excerpts WHERE study_set_id=? ORDER BY created_at,id")?;
    let mut rows = q.query([study])?;
    let mut out = Captures::new();
    while let Some(row) = rows.next()? {
        let raw: Value = serde_json::from_str(&row.get::<_, String>(0)?)?;
        let ex: Excerpt = serde_json::from_value(raw.clone())?;
        out.insert(ex.id.clone(), (ex, raw));
    }
    Ok(out)
}

pub(super) fn addresses(topic: &Topic) -> Vec<Value> {
    let mut entries = objects(topic.extras.get("aexusSources"));
    let mut primary = json!({});
    if let Some(id) = topic.excerpt_id() {
        primary["excerptID"] = json!(id);
    }
    if let Some(doc) = topic.document_id() {
        primary["documentID"] = json!(doc);
    }
    if let Some(page) = topic.page_index() {
        primary["pageIndex"] = json!(page);
    }
    if let Some(color) = topic.color_index() {
        primary["colorIndex"] = json!(color);
    }
    for key in [
        "mediaRange",
        "rects",
        "highlightRect",
        "aexusMediaRange",
        "aexusRect",
        "timeRange",
        "startMs",
        "endMs",
    ] {
        if let Some(v) = topic.extras.get(key) {
            primary[key] = v.clone();
        }
    }
    if topic.excerpt_id().is_some()
        || (topic.document_id().is_some() && topic.page_index().is_some())
    {
        let prior = entries.iter_mut().find(|v| match topic.excerpt_id() {
            Some(id) => source_id(v) == Some(id),
            None => {
                source_id(v).is_none()
                    && v["documentID"] == primary["documentID"]
                    && v["pageIndex"] == primary["pageIndex"]
            }
        });
        if let Some(row) = prior.and_then(Value::as_object_mut) {
            for (k, v) in primary.as_object().unwrap() {
                row.entry(k.clone()).or_insert_with(|| v.clone());
            }
        } else {
            entries.push(primary);
        }
    }
    entries
}

pub(super) fn sync_sources(
    topic: &mut Topic,
    ids: &[String],
    captures: &Captures,
    mut addresses: Vec<Value>,
    hue: Option<i32>,
) {
    for key in [IDS, "aexusMergedExcerptIDs", "mergedExcerptIDs"] {
        topic.extras.insert(
            key.into(),
            if key == IDS {
                json!(ids)
            } else {
                json!(ids.get(1..).unwrap_or_default())
            },
        );
    }
    let mut distinct: Vec<Value> = Vec::new();
    for row in addresses.drain(..) {
        if let Some(id) = source_id(&row) {
            if !ids.iter().any(|s| s == id) {
                continue;
            }
            if let Some(existing) = distinct
                .iter_mut()
                .find(|v| source_id(v) == Some(id))
                .and_then(Value::as_object_mut)
            {
                if let Some(fields) = row.as_object() {
                    for (key, value) in fields {
                        existing.entry(key.clone()).or_insert_with(|| value.clone());
                    }
                }
                continue;
            }
        }
        push_unique(&mut distinct, row);
    }
    let mut addresses = distinct;
    for id in ids {
        let pos = addresses
            .iter()
            .position(|v| source_id(v) == Some(id.as_str()));
        let value = match pos {
            Some(i) => &mut addresses[i],
            None => {
                addresses.push(json!({"excerptID":id}));
                addresses.last_mut().unwrap()
            }
        };
        if let Some((ex, raw)) = captures.get(id) {
            value["excerptID"] = json!(id);
            value["documentID"] = json!(ex.document_id);
            value["pageIndex"] = json!(ex.page_index);
            value["colorIndex"] = json!(hue.unwrap_or(ex.color_index));
            for key in ["mediaRange", "rects", "imagePath"] {
                if let Some(field) = raw.get(key).filter(|v| !v.is_null()) {
                    value[key] = field.clone();
                }
            }
        }
    }
    topic.extras.insert("aexusSources".into(), json!(addresses));
    let old = topic.excerpt_id().map(str::to_owned);
    let next = ids.first().map(String::as_str);
    if old.as_deref() != next {
        for key in [
            "aexusExcerptID",
            "excerptID",
            "aexusDocumentID",
            "documentID",
            "aexusPageIndex",
            "pageIndex",
            "highlightRect",
            "rects",
            "mediaRange",
            "aexusRect",
            "aexusMediaRange",
            "timeRange",
            "startMs",
            "endMs",
        ] {
            topic.extras.remove(key);
        }
    }
    if let Some(id) = next {
        let capture = captures.get(id);
        topic.set_source_metadata(
            Some(id),
            capture.map(|(ex, _)| ex.document_id.as_str()),
            capture.map(|(ex, _)| ex.page_index),
            hue.or_else(|| capture.map(|(ex, _)| ex.color_index)),
        );
        if let Some((_, raw)) = capture {
            for key in ["rects", "mediaRange"] {
                if !raw[key].is_null() {
                    topic.extras.insert(key.into(), raw[key].clone());
                }
            }
        }
    }
    if let Some(n) = hue {
        topic.set_source_metadata(None, None, None, Some(n));
        topic.style.fill = Some(highlight_palette()[n as usize].card_header.to_string());
    }
}

fn append_text(body: &mut String, value: &str) {
    let v = value.trim();
    if v.is_empty() || format!("\n\n{body}\n\n").contains(&format!("\n\n{v}\n\n")) {
        return;
    }
    if !body.is_empty() {
        body.push_str("\n\n");
    }
    body.push_str(v);
}

fn refresh_details(topic: &mut Topic, study: &str, captures: &Captures, time: f64) -> Value {
    let mut detail = topic
        .extras
        .get(DETAILS)
        .cloned()
        .filter(Value::is_object)
        .unwrap_or_else(|| json!({"createdAt":time}));
    let ids = source_ids(topic);
    let primary = ids.first().and_then(|id| captures.get(id));
    detail["id"] = json!(row_key(topic));
    detail["studySetID"] = json!(study);
    detail["title"] = json!(topic.title);
    detail["bodyText"] = json!(topic.notes);
    detail["tags"] = json!(topic.labels);
    detail["updatedAt"] = json!(time);
    detail["excerptID"] = json!(ids.first());
    detail["mergedExcerptIDs"] = json!(ids.get(1..).unwrap_or_default());
    detail["documentID"] = json!(topic.document_id());
    detail["pageIndex"] = json!(topic.page_index());
    detail["colorIndex"] = json!(topic.color_index().unwrap_or(0));
    detail["highlightRect"] = primary
        .and_then(|(_, v)| v["rects"].get(0))
        .cloned()
        .unwrap_or(Value::Null);
    if detail["imagePath"].is_null() {
        detail["imagePath"] = ids
            .iter()
            .find_map(|id| captures.get(id)?.1.get("imagePath")?.as_str())
            .map_or(Value::Null, |s| json!(s));
    }
    topic.extras.insert(DETAILS.into(), detail.clone());
    detail
}

fn save_legacy(c: &Connection, detail: &Value, study: &str) -> Result<()> {
    // Historical rows may carry fields which aren't part of the workbook projection.
    let id = detail["id"].as_str().context("missing projected node ID")?;
    let raw: Option<String> = c
        .query_row(
            "SELECT payload_json FROM mindmap_nodes WHERE id=? AND study_set_id=?",
            params![id, study],
            |r| r.get(0),
        )
        .optional()?;
    if let Some(raw) = raw {
        let mut actual: Value = serde_json::from_str(&raw)?;
        for key in [
            "title",
            "bodyText",
            "tags",
            "updatedAt",
            "excerptID",
            "mergedExcerptIDs",
            "documentID",
            "pageIndex",
            "colorIndex",
            "highlightRect",
            "imagePath",
            "height",
            "comments",
        ] {
            if let Some(value) = detail.get(key) {
                actual[key] = value.clone();
            }
        }
        c.execute("UPDATE mindmap_nodes SET payload_json=?1,updated_at=?2,height=coalesce(?3,height) WHERE id=?4 AND study_set_id=?5",
            params![actual.to_string(),detail["updatedAt"].as_f64(),detail["height"].as_f64(),id,study])?;
    }
    Ok(())
}

pub(super) fn detach(sheet: &mut Sheet, id: &str) -> Option<Topic> {
    if let Some(i) = sheet.floating.iter().position(|t| t.id == id) {
        return Some(sheet.floating.remove(i));
    }
    sheet
        .root
        .remove_child(id)
        .or_else(|| sheet.floating.iter_mut().find_map(|t| t.remove_child(id)))
}

fn structural_owner(book: &Workbook, si: usize, topic: &Topic, target: &(usize, String)) -> bool {
    let sheet = &book.sheets[si];
    let matches = |id: &str| aliases(topic).any(|a| a.eq_ignore_ascii_case(id));
    si != target.0
        || topic.id == sheet.root.id
        || topic.find(&target.1).is_some()
        || book.sheets.iter().any(|s| {
            s.extras
                .get("aexus.margin.childMapID")
                .and_then(Value::as_str)
                .is_some_and(matches)
        })
        || super::all_topics(book).any(|(_, node)| {
            node.link
                .as_deref()
                .and_then(|url| {
                    url.strip_prefix("xmind:#")
                        .or_else(|| url.strip_prefix('#'))
                })
                .is_some_and(matches)
        })
        || sheet
            .relationships
            .iter()
            .any(|r| matches(&r.source) || matches(&r.target))
        || sheet
            .boundaries
            .iter()
            .flat_map(|b| &b.topics)
            .chain(sheet.summaries.iter().flat_map(|s| &s.topics))
            .any(|id| matches(id))
}

fn legacy_references(c: &Connection, study: &str, id: &str, target: &str) -> Result<bool> {
    Ok(c.query_row("SELECT EXISTS(SELECT 1 FROM mindmap_nodes WHERE id=?2 AND study_set_id=?1) AND (
        NOT EXISTS(SELECT 1 FROM mindmap_nodes WHERE id=?3 AND study_set_id=?1) OR
        EXISTS(SELECT 1 FROM cross_links WHERE study_set_id=?1 AND (source_node_id=?2 OR target_node_id=?2)) OR
        EXISTS(SELECT 1 FROM mindmap_frames,json_each(mindmap_frames.payload_json,'$.nodeIDs') f WHERE study_set_id=?1 AND f.value=?2) OR
        EXISTS(SELECT 1 FROM mindmap_nodes n WHERE n.study_set_id=?1 AND
            (json_extract(n.payload_json,'$.childMindMapOwnerID')=?2 OR EXISTS(SELECT 1 FROM json_each(n.payload_json,'$.linkedNodeIDs') WHERE value=?2))))",
        params![study,id,target],|r| r.get(0))?)
}

pub(super) fn run(db: &AexusDatabase, args: MergeArgs) -> Result<Value> {
    let hue = args.color.as_deref().map(color).transpose()?;
    db.with_transaction(|c| merge(c, &args, hue))
}

fn merge(c: &Connection, args: &MergeArgs, hue: Option<i32>) -> Result<Value> {
    let filter = args
        .studyset
        .as_deref()
        .map(|s| resolve_study(c, s))
        .transpose()?;
    let mut target_token = args.into_node.as_deref();
    let mut selected = Vec::new();
    for (index, token) in args.ids.iter().chain(&args.excerpts).enumerate() {
        if let Some(ex) = excerpt(c, token, filter.as_deref())? {
            super::ai_guard::check_page(&ex.document_id, ex.page_index)?;
            push_unique(&mut selected, ex.id);
        } else if index == 0
            && !args.ids.is_empty()
            && !args.excerpts.is_empty()
            && target_token.is_none()
        {
            target_token = Some(token);
        } else {
            bail!("excerpt {token:?} not found");
        }
    }
    ensure!(
        selected.len() >= 2 || (selected.len() == 1 && target_token.is_some()),
        "merge requires two distinct excerpts or a target node and one excerpt"
    );
    let raw: String = c
        .query_row(
            "SELECT s.payload_json FROM excerpts e JOIN study_sets s ON s.id=e.study_set_id
        WHERE e.id=? AND s.is_trashed=0",
            [&selected[0]],
            |r| r.get(0),
        )
        .context("merge requires a study-owned excerpt in an active study")?;
    let study: StudySet = serde_json::from_str(&raw)?;
    let captures = all_captures(c, &study.id)?;
    ensure!(
        selected.iter().all(|id| captures.contains_key(id)),
        "all excerpts must belong to the same study"
    );
    let expected: i64 = c
        .query_row(
            "SELECT revision FROM study_mind_maps WHERE study_set_id=?",
            [&study.id],
            |r| r.get(0),
        )
        .optional()?
        .unwrap_or(0);
    let mut book = snapshot_study_workbook(c, &study)?;
    ensure!(!book.sheets.is_empty(), "the study contains no worksheets");
    let selected_set: HashSet<_> = selected.iter().cloned().collect();
    let mut owners = Vec::new();
    for id in &selected {
        let old = &captures[id].0;
        let mut source = old
            .linked_node_id
            .as_deref()
            .map(|key| locate(&book, key, false))
            .transpose()?
            .flatten();
        if source.is_none() {
            let mut hits = super::all_topics(&book)
                .filter(|(_, t)| source_ids(t).contains(id));
            source = hits.next().map(|(i, t)| (i, t.id.clone()));
            ensure!(
                hits.next().is_none(),
                "excerpt {id} has ambiguous source nodes"
            );
        }
        if let Some(owner) = source {
            push_unique(&mut owners, owner);
        }
    }
    let first = &captures[&selected[0]].0;
    let target = if let Some(token) = target_token {
        locate(&book, token, true)?
            .with_context(|| format!("target node {token:?} not found in this study"))?
    } else if let Some(owner) = owners.first() {
        owner.clone()
    } else {
        let si = book
            .metadata
            .get("activeSheetId")
            .and_then(Value::as_str)
            .and_then(|id| book.sheets.iter().position(|s| s.id == id))
            .unwrap_or(0);
        let mut title = first
            .text
            .trim()
            .lines()
            .next()
            .unwrap_or_default()
            .chars()
            .take(48)
            .collect::<String>();
        if title.is_empty() {
            title = format!("摘录 · 第 {} 页", i64::from(first.page_index) + 1);
        }
        let topic = Topic::new(title);
        let id = topic.id.clone();
        book.sheets[si].root.children.push(topic);
        (si, id)
    };
    let target_ref = book.sheets[target.0]
        .find(&target.1)
        .context("target disappeared")?;
    super::ai_guard::check_topic_allowed(target_ref, Some(&captures))?;
    let target_legacy = row_key(target_ref).to_owned();
    let mut combined_ids = source_ids(target_ref);
    for (ex, _) in captures.values() {
        if ex
            .linked_node_id
            .as_deref()
            .is_some_and(|id| aliases(target_ref).any(|a| a == id))
        {
            push_unique(&mut combined_ids, ex.id.clone());
        }
    }
    for id in &selected {
        push_unique(&mut combined_ids, id.clone());
    }
    let hue = hue
        .or_else(|| target_ref.color_index())
        .unwrap_or(first.color_index);
    ensure!((0..16).contains(&hue), "target has an invalid color");
    let time = now_millis();
    let mut target_addresses = addresses(target_ref);
    let mut archived = objects(target_ref.extras.get("aexusMergedTopics"));
    let mut comments = objects(
        target_ref
            .extras
            .get(DETAILS)
            .and_then(|d| d.get("comments")),
    );
    let mut labels = target_ref.labels.clone();
    let mut absorbed = Vec::new();
    let mut retained = Vec::new();
    for (si, id) in owners {
        if id == target.1 {
            continue;
        }
        let source = book.sheets[si]
            .find(&id)
            .context("source node disappeared")?;
        super::ai_guard::check_topic_allowed(source, Some(&captures))?;
        let old_key = row_key(source).to_owned();
        let mut other = source_ids(source);
        for (ex, _) in captures.values() {
            if ex
                .linked_node_id
                .as_deref()
                .is_some_and(|key| aliases(source).any(|a| a == key))
            {
                push_unique(&mut other, ex.id.clone());
            }
        }
        other.retain(|s| !selected_set.contains(s));
        for label in &source.labels {
            push_unique(&mut labels, label.clone());
        }
        for v in objects(source.extras.get(DETAILS).and_then(|d| d.get("comments"))) {
            push_unique(&mut comments, v);
        }
        let original_addresses = addresses(source);
        for v in &original_addresses {
            if source_id(v).is_some_and(|cap| selected_set.contains(cap)) {
                push_unique(&mut target_addresses, v.clone());
            }
        }
        let has_external_address = original_addresses.iter().any(|v| source_id(v).is_none());
        let keep = args.keep_nodes
            || !other.is_empty()
            || has_external_address
            || structural_owner(&book, si, source, &target)
            || legacy_references(c, &study.id, &old_key, &target_legacy)?;
        if keep {
            let source = book.sheets[si]
                .find_mut(&id)
                .context("source node disappeared")?;
            sync_sources(source, &other, &captures, original_addresses, None);
            let detail = refresh_details(source, &study.id, &captures, time);
            save_legacy(c, &detail, &study.id)?;
            retained.push(id);
        } else {
            let mut moved =
                detach(&mut book.sheets[si], &id).context("source subtree cannot be detached")?;
            let target_topic = book.sheets[target.0]
                .find_mut(&target.1)
                .context("target disappeared during merge")?;
            target_topic.children.append(&mut moved.children);
            for prior in objects(moved.extras.remove("aexusMergedTopics").as_ref()) {
                push_unique(&mut archived, prior);
            }
            push_unique(&mut archived, serde_json::to_value(&moved)?);
            c.execute("UPDATE mindmap_nodes SET parent_id=?1,payload_json=json_set(payload_json,'$.parentID',?1,'$.updatedAt',?4),
                updated_at=?4 WHERE study_set_id=?2 AND parent_id=?3",params![target_legacy,study.id,old_key,time])?;
            c.execute(
                "DELETE FROM mindmap_nodes WHERE id=? AND study_set_id=?",
                params![old_key, study.id],
            )?;
            absorbed.push(id);
        }
    }
    let target_topic = book.sheets[target.0]
        .find_mut(&target.1)
        .context("target disappeared during merge")?;
    if let Some(title) = args.title.as_deref().filter(|s| !s.trim().is_empty()) {
        target_topic.title = title.to_owned();
    }
    for id in &selected {
        let ex = &captures[id].0;
        append_text(&mut target_topic.notes, &ex.effective_cloze_markup());
        for tag in &ex.tags {
            push_unique(&mut labels, tag.clone());
        }
    }
    target_topic.labels = labels;
    target_topic.collapsed = false;
    if !archived.is_empty() {
        target_topic
            .extras
            .insert("aexusMergedTopics".into(), json!(archived));
    }
    sync_sources(
        target_topic,
        &combined_ids,
        &captures,
        target_addresses,
        Some(hue),
    );
    let mut detail = refresh_details(target_topic, &study.id, &captures, time);
    detail["comments"] = json!(comments);
    let height = detail["height"]
        .as_f64()
        .unwrap_or(92.0)
        .max(92.0 + 28.0 * selected.len() as f64)
        .min(280.0);
    detail["height"] = json!(height);
    target_topic.extras.insert(DETAILS.into(), detail.clone());
    save_legacy(c, &detail, &study.id)?;
    for id in &combined_ids {
        if !captures.contains_key(id) {
            continue;
        }
        // update both indexed columns and JSON, retaining all native/extension fields.
        c.execute("UPDATE excerpts SET color_index=?1,payload_json=json_set(payload_json,'$.colorIndex',?1,
            '$.linkedNodeID',?2,'$.updatedAt',max(coalesce(json_extract(payload_json,'$.updatedAt'),0)+1,?5))
            WHERE study_set_id=?3 AND id=?4",params![hue,target.1,study.id,id,time])?;
    }
    let mut seen = strings(book.metadata.get("aexus.margin.seenCaptures"));
    for id in &selected {
        push_unique(&mut seen, id.clone());
    }
    book.metadata
        .insert("aexus.margin.seenCaptures".into(), json!(seen));
    let revision = write_workbook(c, &study.id, &book, Some(expected))?;
    Ok(
        json!({"id":target.1,"studySetID":study.id,"targetNode":detail,"mergedExcerptIDs":selected,
        "absorbedSecondaryNodeIDs":absorbed,"retainedSecondaryNodeIDs":retained,"revision":revision,"ipcSynced":false}),
    )
}
