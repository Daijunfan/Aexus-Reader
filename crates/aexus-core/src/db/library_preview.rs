use super::AexusDatabase;
use crate::models::MindMapNode;
use aexus_mind::{layout::compute_sheet_layout_with_resources, Sheet, Topic, Workbook};
use super::excerpt_comments::row_id;
use anyhow::Result;
use serde::{Deserialize, Deserializer, Serialize};
use unicode_segmentation::UnicodeSegmentation;
use std::collections::{HashMap, HashSet};

#[derive(Default, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct LibraryStudyPreview {
    pub node_count: usize,
    pub excerpt_count: usize,
    pub flashcard_count: usize,
    pub due_count: usize,
    pub nodes: Vec<LibraryPreviewNode>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct LibraryPreviewNode {
    pub id: String,
    #[serde(rename = "parentID")]
    pub parent_id: Option<String>,
    pub x: f64,
    pub y: f64,
    pub width: f64,
    pub height: f64,
    pub color_index: i32,
    pub title: String,
    pub body_text: String,
}

fn cover_body(raw: &str) -> String {
    if raw.contains("{{") || raw.contains("==") || raw.contains('<') {
        return super::review_sync::preview(raw, false).graphemes(true).take(220).collect();
    }
    raw.graphemes(true).take(220).collect()
}

fn topic_body(topic: &Topic) -> &str {
    let detail = topic.extras.get("aexus.margin.nodeDetails");
    let field = |key: &str| detail.and_then(|d| d.get(key))
        .or_else(|| topic.native_fields.get(key)).or_else(|| topic.extras.get(key));
    if let Some(body) = field("bodyText").and_then(|v| v.as_str()) {
        return body;
    }
    // Old native projections append comments and $formula$ blocks in order.
    // Remove only their exact recorded suffix; arbitrary authored notes stay intact.
    let mut body = topic.notes.as_str();
    for comment in field("comments").and_then(|v| v.as_array()).into_iter().flatten().rev() {
        let Some(content) = comment["content"].as_str().filter(|s| !s.is_empty()) else { continue };
        let prefix = if comment["kind"] == "latex" {
            body.strip_suffix('$').and_then(|s| s.strip_suffix(content)).and_then(|s| s.strip_suffix('$'))
        } else {
            body.strip_suffix(content)
        };
        let Some(rest) = prefix.and_then(|s| if s.is_empty() { Some(s) } else { s.strip_suffix("\n\n") }) else {
            return &topic.notes;
        };
        body = rest;
    }
    body
}

impl From<MindMapNode> for LibraryPreviewNode {
    fn from(node: MindMapNode) -> Self {
        Self {
            id: node.id, parent_id: node.parent_id, x: node.x, y: node.y,
            width: node.width, height: node.height, color_index: node.color_index,
            title: node.title, body_text: cover_body(&node.body_text),
        }
    }
}

const PROJECTION: &str = "aexus.margin.frameProjectionVersion";
const CAPTURES: &str = "aexus.margin.seenCaptures";
const OWNER: &str = "aexus.margin.childMapID";
const LEGACY: &str = "aexus.margin.legacyNodeID";
const DETAILS: &str = "aexus.margin.nodeDetails";

fn structural_root(projected: bool, index: usize, child: bool, legacy: bool) -> bool {
    projected && (index == 0 || child) && !legacy
}

// Read structural counts without constructing real topics, body strings or geometry.
fn workbook_node_count(raw: &str, native_root: bool) -> Result<usize> {
    use serde::de::IgnoredAny;
    #[derive(Default, Deserialize)]
    struct Origin {
        #[serde(rename = "aexus.margin.legacyNodeID")] legacy: Option<IgnoredAny>,
        #[serde(rename = "aexus.margin.nodeDetails")] details: Option<IgnoredAny>,
        #[serde(rename = "aexus.margin.childMapID")] owner: Option<IgnoredAny>,
        #[serde(rename = "aexus.margin.frameProjectionVersion")] projection: Option<IgnoredAny>,
        #[serde(rename = "aexus.margin.seenCaptures")] captures: Option<IgnoredAny>,
    }
    #[derive(Deserialize)]
    struct Branch { #[serde(default, deserialize_with = "children")] children: usize }
    fn children<'de, D: Deserializer<'de>>(d: D) -> std::result::Result<usize, D::Error> {
        Ok(Vec::<Branch>::deserialize(d)?.into_iter().map(|b| 1 + b.children).sum())
    }
    #[derive(Deserialize)]
    struct Root { #[serde(default, deserialize_with = "children")] children: usize, #[serde(default)] extras: Origin }
    #[derive(Deserialize)]
    struct CountSheet { root: Root, #[serde(default)] extras: Origin, #[serde(default, deserialize_with = "children")] floating: usize }
    #[derive(Deserialize)]
    struct CountBook { sheets: Vec<CountSheet>, #[serde(default)] metadata: Origin }
    let book: CountBook = serde_json::from_str(raw)?;
    let projected = book.metadata.projection.is_some() || book.metadata.captures.is_some();
    Ok(book.sheets.into_iter().enumerate().map(|(i, s)| {
        let native = s.root.extras.legacy.is_some() || s.root.extras.details.is_some() || i == 0 && native_root;
        usize::from(!structural_root(projected, i, s.extras.owner.is_some(), native)) + s.root.children + s.floating
    }).sum())
}

struct Cover<'a> { sheet: &'a Sheet, topics: Vec<(&'a Topic, Option<&'a str>)>, projected: bool }

fn workbook_cover<'a>(book: &'a Workbook, native_root: bool, result: &mut LibraryStudyPreview) -> Option<Cover<'a>> {
    let projected = book.metadata.contains_key(PROJECTION) || book.metadata.contains_key(CAPTURES);
    let mut cover = None;
    for (index, sheet) in book.sheets.iter().enumerate() {
        let child = sheet.extras.get(OWNER).is_some_and(|v| !v.is_null());
        let native = index == 0 && native_root || [LEGACY, DETAILS].iter().any(|&key| sheet.root.extras.get(key).is_some_and(|v| !v.is_null()));
        let synthetic = structural_root(projected, index, child, native);
        result.node_count += sheet.topic_count() - usize::from(synthetic);
        if child || cover.is_some() { continue; }
        let mut topics = Vec::new();
        let mut stack: Vec<_> = sheet.floating.iter().rev().map(|t| (t, None)).collect();
        if synthetic { stack.extend(sheet.root.children.iter().rev().map(|t| (t, None))); }
        else { stack.push((&sheet.root, None)); }
        while let Some((topic, parent)) = stack.pop() {
            if topic.extras.get(DETAILS).and_then(|d| d.get("childMindMapOwnerID"))
                .or_else(|| topic.extras.get("childMindMapOwnerID")).or_else(|| topic.native_fields.get("childMindMapOwnerID"))
                .is_some_and(|v| !v.is_null()) { continue; }
            topics.push((topic, parent));
            stack.extend(topic.children.iter().rev().map(|c| (c, Some(row_id(topic)))));
        }
        if !topics.is_empty() { cover = Some(Cover { sheet, topics, projected }); }
    }
    cover
}

// nodeDetails records each field's projection baseline, not a comparable writer clock.
// Native rich-card bodies are mirrored on save; independent outline/geometry edits
// differ from that baseline and must survive subsequent native changes.
fn merged_node(raw: MindMapNode, topic: &Topic, parent: Option<&str>) -> LibraryPreviewNode {
    let detail = topic.extras.get(DETAILS);
    let field = |key: &str| detail.and_then(|v| v.get(key));
    let mut node = LibraryPreviewNode::from(raw);
    // Plain ancestors materialized for rich children still keep their notes in the workbook.
    if detail.is_none() { node.body_text = cover_body(topic_body(topic)); }
    node.parent_id = parent.map(str::to_owned);
    if field("title").and_then(|v| v.as_str()) != Some(topic.title.as_str()) { node.title = topic.title.clone(); }
    if let Some(color) = topic.color_index() {
        if field("colorIndex").and_then(|v| v.as_i64()) != Some(i64::from(color)) { node.color_index = color; }
    }
    if let Some(p) = &topic.position {
        let xy = field("x").and_then(|v| v.as_f64()).zip(field("y").and_then(|v| v.as_f64()));
        if xy != Some((p.x, p.y)) { node.x = p.x; node.y = p.y; }
    }
    if let Some(width) = topic.style.fixed_width.filter(|w| w.is_finite() && *w > 0.) {
        if field("width").and_then(|v| v.as_f64()) != Some(width) { node.width = width; }
    }
    node
}

impl Cover<'_> {
    fn sample(&self, book: &Workbook, native: Vec<MindMapNode>) -> Vec<LibraryPreviewNode> {
        let by_row: HashMap<_, _> = self.topics.iter().map(|&(t,p)| (row_id(t), (t,p))).collect();
        let mut nodes: Vec<_> = native.into_iter().filter_map(|n| {
            let &(topic, parent) = by_row.get(n.id.as_str())?;
            Some(merged_node(n, topic, parent))
        }).collect();
        if nodes.len() == 48 || nodes.len() == self.topics.len() { return nodes; }
        let emitted: HashSet<_> = nodes.iter().map(|n| n.id.clone()).collect();
        let by_graph: HashMap<_,_> = self.topics.iter().map(|&(t,p)| (t.id.as_str(),(t,p))).collect();
        let layout = compute_sheet_layout_with_resources(self.sheet, false, &book.resources);
        nodes.extend(layout.nodes.into_iter().filter_map(|n| {
            let &(topic, parent) = by_graph.get(n.id.as_str())?;
            let id = if self.projected { row_id(topic) } else { &topic.id };
            if emitted.contains(id) { return None; }
            Some(LibraryPreviewNode { id: id.to_owned(), parent_id: if self.projected { parent.map(str::to_owned) }
                else { n.parent_id.filter(|p| by_graph.contains_key(p.as_str())) }, x:n.x, y:n.y, width:n.width, height:n.height,
                color_index:topic.color_index().unwrap_or_default(), title:topic.title.clone(), body_text:cover_body(topic_body(topic)) })
        }).take(48 - nodes.len()));
        nodes
    }
}

impl AexusDatabase {
    /// Read visible shelf cards without creating a workbook or taking a SQLite write reservation.
    pub fn library_study_previews(&self, study_set_ids: &[String]) -> Result<HashMap<String, LibraryStudyPreview>> {
        self.library_study_previews_with_options(study_set_ids, true)
    }

    pub fn library_study_previews_with_options(&self, study_set_ids: &[String], include_nodes: bool)
        -> Result<HashMap<String, LibraryStudyPreview>> {
        let now = crate::models::now_millis();
        let ids: Vec<_> = study_set_ids.iter().collect::<HashSet<_>>().into_iter().collect();
        let mut result = HashMap::with_capacity(ids.len());
        // Limit the number of large workbook payloads held while releasing the connection for layout.
        for chunk in ids.chunks(8) {
            let requested = serde_json::to_string(chunk)?;
            let records = self.with_conn(|conn| {
                // Scope via the study_set_id prefix of idx_flashcards_due. Swift payload dueAt
                // is milliseconds even in legacy rows whose SQL due_at sort key is seconds.
                let mut query = conn.prepare_cached("WITH requested AS (SELECT value AS id FROM json_each(?1)),
                    cards AS (SELECT study_set_id, count(*) total,
                        count(*) FILTER (WHERE json_extract(payload_json,'$.dueAt') <= ?3) due FROM flashcards
                        WHERE study_set_id IN (SELECT id FROM requested) GROUP BY study_set_id)
                    SELECT s.id, w.payload_json,
                    (SELECT count(*) FROM excerpts WHERE study_set_id=s.id),
                    CASE WHEN w.study_set_id IS NULL THEN
                        (SELECT count(*) FROM mindmap_nodes WHERE study_set_id=s.id) ELSE 0 END,
                    CASE WHEN ?2 AND w.study_set_id IS NULL THEN (SELECT json_group_array(json(payload_json))
                        FROM (SELECT n.payload_json FROM mindmap_nodes n WHERE n.study_set_id=s.id
                            AND json_extract(n.payload_json,'$.childMindMapOwnerID') IS NULL
                            ORDER BY n.sort_order, n.updated_at, n.rowid LIMIT 48)) END,
                    coalesce(cards.total,0), coalesce(cards.due,0),
                    EXISTS(SELECT 1 FROM mindmap_nodes n WHERE n.study_set_id=s.id AND n.id=json_extract(w.payload_json,'$.sheets[0].root.id'))
                    FROM requested JOIN study_sets s ON s.id=requested.id LEFT JOIN study_mind_maps w ON w.study_set_id=s.id
                    LEFT JOIN cards ON cards.study_set_id=s.id")?;
                let rows = query.query_map(rusqlite::params![requested, include_nodes, now], |r| Ok((
                    r.get::<_, String>(0)?, r.get::<_, Option<String>>(1)?, r.get::<_, bool>(7)?,
                    r.get::<_, Option<String>>(4)?, LibraryStudyPreview { excerpt_count: r.get(2)?, node_count: r.get(3)?,
                        flashcard_count: r.get(5)?, due_count: r.get(6)?, ..Default::default() },
                )))?;
                Ok(rows.collect::<rusqlite::Result<Vec<_>>>()?)
            })?;
            let mut books = Vec::new();
            for (id, workbook, native_root, sample, mut preview) in records {
                if let Some(raw) = workbook {
                    if include_nodes {
                        books.push((id.clone(), serde_json::from_str::<Workbook>(&raw)?, native_root));
                    } else {
                        preview.node_count = workbook_node_count(&raw, native_root)?;
                    }
                } else if let Some(sample) = sample {
                    let nodes: Vec<MindMapNode> = serde_json::from_str(&sample)?;
                    preview.nodes = nodes.into_iter().map(Into::into).collect();
                }
                result.insert(id, preview);
            }
            let covers: Vec<_> = books.iter().filter_map(|(id, book, native_root)| {
                workbook_cover(book, *native_root, result.get_mut(id)?).map(|c| (id, book, c))
            }).collect();
            let keys: HashMap<_, Vec<_>> = covers.iter().filter(|(_,_,c)| c.projected)
                .map(|(id,_,c)| (id.as_str(), c.topics.iter().map(|(t,_)| row_id(t)).collect())).collect();
            let mut native = HashMap::new();
            if !keys.is_empty() {
                self.with_conn(|conn| {
                    let mut q = conn.prepare_cached("SELECT s.key, (SELECT json_group_array(json(payload_json))
                        FROM (SELECT n.payload_json FROM mindmap_nodes n WHERE n.study_set_id=s.key
                            AND n.id IN (SELECT value FROM json_each(s.value))
                            ORDER BY n.sort_order, n.updated_at, n.rowid LIMIT 48)) FROM json_each(?1) s")?;
                    let mut rows = q.query([serde_json::to_string(&keys)?])?;
                    while let Some(row) = rows.next()? { native.insert(row.get::<_,String>(0)?, row.get::<_,String>(1)?); }
                    Ok(())
                })?;
            }
            for (id, book, cover) in covers {
                let rows = native.get(id).map(|raw| serde_json::from_str(raw)).transpose()?.unwrap_or_default();
                result.get_mut(id).expect("requested study").nodes = cover.sample(book, rows);
            }
        }
        Ok(result)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::StudySet;

    #[test]
    fn cover_uses_body_without_comments_and_truncates_projected_graphemes() {
        let mut topic = Topic::new("Title");
        topic.notes = "Body\n\ncomment\n\n$x$".into();
        topic.extras.insert("aexus.margin.nodeDetails".into(), serde_json::json!({
            "comments": [{"kind":"text","content":"comment"},{"kind":"latex","content":"x"}]
        }));
        assert_eq!(topic_body(&topic), "Body");
        topic.extras.get_mut("aexus.margin.nodeDetails").unwrap()["bodyText"] = serde_json::json!("");
        assert_eq!(topic_body(&topic), "");
        let emoji = "👩‍🔬";
        let raw = format!("{{{{c1::答::提示}}}}{}", emoji.repeat(220));
        assert_eq!(cover_body(&raw), format!("答{}", emoji.repeat(219)));
    }

    #[test]
    fn projected_fields_follow_native_changes_while_independent_fields_stay_authored() -> Result<()> {
        let mut raw: MindMapNode = serde_json::from_value(serde_json::json!({
            "id":"old-card","studySetID":"study","title":"Original","bodyText":"Body","colorIndex":1,
            "x":64,"y":120,"width":248,"height":108,"createdAt":1,"updatedAt":1000
        }))?;
        let mut topic = Topic::new(&raw.title);
        topic.position = Some(aexus_mind::Point2D::new(raw.x, raw.y));
        topic.style.fixed_width = Some(raw.width);
        topic.set_source_metadata(None, None, None, Some(raw.color_index));
        topic.extras.insert(DETAILS.into(), serde_json::to_value(&raw)?);
        raw.updated_at = 3.;
        raw.title = "Native change".into();
        raw.body_text = "Native body".into();
        raw.x = 74.; raw.width = 280.; raw.height = 116.; raw.color_index = 2;
        let native = merged_node(raw.clone(), &topic, None);
        assert_eq!((native.x,native.y,native.width,native.height), (74.,120.,280.,116.));
        assert_eq!((native.title.as_str(),native.body_text.as_str(),native.color_index), ("Native change","Native body",2));
        topic.title = "Authored title".into();
        topic.position = Some(aexus_mind::Point2D::new(180.,240.));
        topic.style.fixed_width = Some(300.);
        topic.set_source_metadata(None, None, None, Some(4));
        let edited = merged_node(raw, &topic, None);
        assert_eq!((edited.x,edited.y,edited.width,edited.height), (180.,240.,300.,116.));
        assert_eq!((edited.title.as_str(),edited.body_text.as_str(),edited.color_index), ("Authored title","Native body",4));
        Ok(())
    }

    #[test]
    fn persisted_projection_keeps_native_geometry_and_honors_subsequent_workbook_edits() -> Result<()> {
        use aexus_mind::Point2D;
        let db = AexusDatabase::open_in_memory()?;
        let mut study = StudySet::new("A native study", vec![]);
        study.layout_style = crate::models::MindMapLayoutStyle::Freeform;
        db.upsert_study_set(&study)?;
        let ids = std::slice::from_ref(&study.id);
        assert_eq!(db.library_study_previews(ids)?[&study.id].node_count, 0);
        assert!(db.get_study_workbook(&study.id)?.is_none());
        db.with_transaction(|conn| {
            let raw = serde_json::json!({"id":"old-card","studySetID":study.id,"title":"Original","bodyText":"Body",
                "x":64,"y":120,"width":248,"height":108,"createdAt":1,"updatedAt":2});
            conn.execute("INSERT INTO mindmap_nodes(id,study_set_id,x,y,width,height,updated_at,payload_json)
                VALUES('old-card',?1,64,120,248,108,2,?2)", rusqlite::params![study.id,raw.to_string()])?;
            Ok(())
        })?;
        let (revision, mut book) = db.load_or_create_workbook(&study.id)?;
        let read = || db.library_study_previews(ids).map(|mut map| map.remove(&study.id).unwrap());
        let preview = read()?;
        assert_eq!((preview.node_count, preview.nodes.len()), (1, 1));
        let node = &preview.nodes[0];
        assert_eq!((node.id.as_str(), node.parent_id.as_deref()), ("old-card", None));
        assert_eq!((node.x,node.y,node.width,node.height), (64.,120.,248.,108.));
        assert_eq!(db.library_study_previews_with_options(ids, false)?[&study.id].node_count, 1);
        db.with_transaction(|conn| {
            conn.execute("UPDATE mindmap_nodes SET x=74,updated_at=3,payload_json=json_set(payload_json,
                '$.x',74,'$.updatedAt',3,'$.title','Native change') WHERE id='old-card'", [])?;
            Ok(())
        })?;
        let native = read()?;
        assert_eq!((native.nodes[0].x,native.nodes[0].title.as_str()), (74.,"Native change"));
        let topic = &mut book.sheets[0].floating[0];
        topic.title = "Edited in workbook".into();
        topic.position = Some(Point2D::new(180., 240.));
        topic.style.fixed_width = Some(300.);
        let next = db.save_study_workbook(&study.id, &book, Some(revision))?;
        let edited = read()?;
        let node = &edited.nodes[0];
        assert_eq!((node.x,node.y,node.width,node.height), (180.,240.,300.,108.));
        assert_eq!(node.title, "Edited in workbook");
        book.sheets[0].floating.clear();
        db.save_study_workbook(&study.id, &book, Some(next))?;
        let removed = read()?;
        assert_eq!((removed.node_count, removed.nodes.len()), (0, 0));
        Ok(())
    }

    #[test]
    fn plain_ancestor_keeps_authored_notes_after_rich_child_materializes_it() -> Result<()> {
        let db = AexusDatabase::open_in_memory()?;
        let study = StudySet::new("Mixed projection", vec![]);
        db.upsert_study_set(&study)?;
        let (revision, mut book) = db.load_or_create_workbook(&study.id)?;
        assert!(book.metadata.contains_key(CAPTURES));
        let mut plain = Topic::new("Plain parent");
        plain.notes = "Old".into();
        let id = plain.id.clone();
        let mut child = Topic::new("Rich child");
        child.extras.insert(DETAILS.into(), serde_json::json!({
            "title":"Rich child","bodyText":"Child body","comments":[],"tags":[],"colorIndex":0
        }));
        plain.children.push(child);
        book.sheets[0].floating.push(plain);
        let revision = db.save_study_workbook(&study.id, &book, Some(revision))?;
        let native = || db.with_conn(|conn| {
            let raw: String = conn.query_row("SELECT payload_json FROM mindmap_nodes WHERE study_set_id=?1 AND id=?2",
                rusqlite::params![study.id,id], |r| r.get(0))?;
            Ok(serde_json::from_str::<MindMapNode>(&raw)?)
        });
        let before = native()?;
        assert_eq!(before.body_text, "Old");
        let (_, mut book) = db.get_study_workbook(&study.id)?.unwrap();
        let plain = book.sheets[0].find_mut(&id).unwrap();
        assert!(!plain.extras.contains_key(DETAILS));
        plain.notes = "New".into();
        db.save_study_workbook(&study.id, &book, Some(revision))?;
        let (_, stored) = db.get_study_workbook(&study.id)?.unwrap();
        let plain = stored.sheets[0].find(&id).unwrap();
        assert!(!plain.extras.contains_key(DETAILS));
        assert_eq!(plain.notes, "New");
        assert_eq!(native()?.body_text, "Old");
        let previews = db.library_study_previews(std::slice::from_ref(&study.id))?;
        let node = previews[&study.id].nodes.iter().find(|n| n.id == id).unwrap();
        assert_eq!(node.body_text, "New");
        assert_eq!((node.x,node.y,node.width,node.height), (before.x,before.y,before.width,before.height));
        Ok(())
    }

    #[test]
    fn native_preview_counts_all_nodes_without_materializing_a_workbook() -> Result<()> {
        let db = AexusDatabase::open_in_memory()?;
        let study = StudySet::new("native", vec![]);
        db.upsert_study_set(&study)?;
        db.with_transaction(|conn| {
            conn.execute("WITH RECURSIVE seq(i) AS (VALUES(1) UNION ALL SELECT i+1 FROM seq WHERE i<52)
                INSERT INTO mindmap_nodes(id,study_set_id,sort_order,updated_at,payload_json)
                SELECT 'n'||i,?1,i,1,json_object('id','n'||i,'studySetID',?1,'title','T'||i,
                  'x',i,'createdAt',1,'updatedAt',1,'childMindMapOwnerID',CASE WHEN i=1 THEN 'owner' END) FROM seq",
                [&study.id])?;
            Ok(())
        })?;
        let other = StudySet::new("other", vec![]);
        db.upsert_study_set(&other)?;
        for (sid, due) in [(&study.id, 1.), (&study.id, f64::MAX), (&other.id, 1.)] {
            let mut card = aexus_review::Flashcard::new(sid, "deck", "", "", "");
            card.due_at = due;
            db.upsert_flashcard(&card)?;
        }
        db.with_transaction(|c| { c.execute("UPDATE flashcards SET due_at=1", [])?; Ok(()) })?;
        let changes = || db.with_conn(|c| Ok(c.query_row("SELECT total_changes()", [], |r| r.get::<_, i64>(0))?));
        let before = changes()?;
        let data = db.library_study_previews(&[study.id.clone(), study.id.clone(), "missing".into()])?;
        assert_eq!(data.len(), 1);
        let preview = &data[&study.id];
        assert_eq!((preview.node_count, preview.excerpt_count, preview.nodes.len()), (52, 0, 48));
        assert_eq!((preview.nodes[0].id.as_str(), preview.nodes[0].x), ("n2", 2.));
        assert_eq!((preview.flashcard_count, preview.due_count), (2, 1));
        let list = db.library_study_previews_with_options(&[study.id.clone(), other.id.clone()], false)?;
        assert!(list[&study.id].nodes.is_empty());
        assert_eq!((list[&study.id].node_count, list[&study.id].flashcard_count, list[&other.id].due_count), (52, 2, 1));
        let nested = r#"{"sheets":[{"root":{"children":[{}],"extras":{"children":[{}]}},"floating":[{}]}]}"#;
        assert_eq!(workbook_node_count(nested, false)?, 3);
        assert_eq!(changes()?, before);
        Ok(())
    }
}
