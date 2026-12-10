//! Search may omit a pristine container, never its children or floating trees.
use aexus_mind::{Sheet, Topic, TopicStyle};
use anyhow::Result;
use rusqlite::{params, Connection};
use serde_json::{json, Value};

pub(super) const KEY: &str = "aexus.margin.projectedRoot";
const OWNER: &str = "aexus.margin.childMapID";
const VERSION: u8 = 1;

fn identity(study: &str, sheet: &Sheet) -> Value {
    json!({
        "version": VERSION,
        "studySetID": study,
        "sheetID": sheet.id,
        "nodeID": sheet.root.id,
        "childMindMapOwnerID": sheet.extras.get(OWNER),
        "title": sheet.root.title,
    })
}

/// Only the generator knows when the central topic was synthesized. Keep the
/// provenance on its sheet so copying the topic cannot transfer that identity.
pub(super) fn mark(study: &str, sheet: &mut Sheet) {
    let origin = identity(study, sheet);
    sheet.extras.insert(KEY.into(), origin);
}

// Match Topic::new without cloning the subtree or generating a comparison UUID.
// Destructuring exhaustively makes new authored fields require a decision here.
fn pristine(root: &Topic) -> bool {
    let Topic {
        id: _, title: _, children: _, skeleton, style, notes, labels, markers, link,
        equation, task, callout, sticker, callout_offset, callout_style, collapsed,
        position, foreign_id, extras, native_fields,
    } = root;
    extras.is_empty() && native_fields.is_empty() && notes.is_empty()
        && labels.is_empty() && markers.is_empty() && !*collapsed
        && skeleton.is_none() && link.is_none() && equation.is_none() && task.is_none()
        && callout.is_none() && sticker.is_none() && callout_offset.is_none()
        && callout_style.is_none() && position.is_none() && foreign_id.is_none()
        && style == &TopicStyle::default()
}

fn referenced(sheet: &Sheet) -> bool {
    let root = &sheet.root.id;
    sheet.relationships.iter().any(|edge| {
        edge.source.eq_ignore_ascii_case(root) || edge.target.eq_ignore_ascii_case(root)
    }) || sheet.boundaries.iter().flat_map(|frame| &frame.topics)
        .chain(sheet.summaries.iter().flat_map(|summary| &summary.topics))
        .any(|id| id.eq_ignore_ascii_case(root))
}

pub(super) fn hidden(conn: &Connection, study: &str, sheet: &Sheet) -> Result<bool> {
    // Legacy snapshots have no way to distinguish a generated root from an
    // independently authored central topic with the same title and defaults.
    let Some(origin) = sheet.extras.get(KEY) else { return Ok(false); };
    if study.is_empty() || sheet.id.is_empty() || sheet.root.id.is_empty()
        || sheet.extras.get(OWNER).is_some_and(|owner| {
            owner.as_str().is_none_or(|id| id.trim().is_empty())
        })
        || origin != &identity(study, sheet) || !pristine(&sheet.root) || referenced(sheet)
    {
        return Ok(false);
    }

    // Materializing a child can create an actual ancestor row without adding
    // details to the central topic. Probe the generated uppercase UUID and its
    // lowercase spelling through the primary key only for remaining candidates.
    let exists: bool = conn.prepare_cached(
        "SELECT EXISTS(SELECT 1 FROM mindmap_nodes WHERE id IN (?1, lower(?1)) AND study_set_id=?2)",
    )?.query_row(params![sheet.root.id, study], |row| row.get(0))?;
    Ok(!exists)
}

/// Raw backup and version restores bypass the workbook writer. Only delete a
/// matching generated row, never reserialize a workbook or replace adjacent hits.
pub(crate) fn repair(conn: &Connection, owner: Option<&str>, after_rowid: i64) -> Result<()> {
    let mut query = conn.prepare(
        "SELECT study_set_id,payload_json FROM study_mind_maps
         WHERE (?1 IS NULL OR study_set_id=?1) AND instr(payload_json,?2)>0",
    )?;
    let mut books = query.query(params![owner, KEY])?;
    let mut remove = conn.prepare_cached(
        "DELETE FROM aexus_fts WHERE rowid IN (
           SELECT rowid FROM aexus_fts WHERE rowid>?1 AND aexus_fts MATCH ?2
             AND entity_kind='mindMapNode' AND study_set_id=?3 AND entity_id=?4 AND title=?5
             AND document_id='' AND page_index=0 AND body='' AND tags='')",
    )?;
    while let Some(row) = books.next()? {
        let study: String = row.get(0)?;
        let raw: String = row.get(1)?;
        let Ok(book) = serde_json::from_str::<aexus_mind::Workbook>(&raw) else { continue; };
        for sheet in &book.sheets {
            let root = &sheet.root;
            // Projection produces UUIDs. No arbitrary imported ID enters MATCH.
            if uuid::Uuid::parse_str(&root.id).is_err() || !hidden(conn, &study, sheet)? { continue; }
            let candidate = format!("entity_id:\"{}\"", root.id);
            remove.execute(params![after_rowid, candidate, study, root.id, root.title])?;
        }
    }
    Ok(())
}
