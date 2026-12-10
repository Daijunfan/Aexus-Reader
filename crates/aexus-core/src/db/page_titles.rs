//! Generated page labels share the same spelling across initial indexing, renames and repair.
use anyhow::Result;
use rusqlite::{params, Connection};

#[cfg(test)]
mod tests;

const PAGE_SEPARATOR: &str = " · P.";
const OCR_SEPARATOR: &str = " · OCR P.";
const PAGE_KEY: &str = "entity_kind='documentPage' AND
    entity_id IN (document_id||':p'||page_index, document_id||'#p'||page_index)";
const LOCAL_PAGE: &str = "coalesce(study_set_id,'')='' AND
    CAST(page_index AS TEXT)=CAST(CAST(page_index AS INTEGER) AS TEXT) AND
    CAST(page_index AS INTEGER) BETWEEN 0 AND 2147483647";

pub(super) enum Label<'a> {
    /// Imports may supply a chapter name or a custom page title.
    Imported(&'a str),
    /// A background job's document title can predate a rename.
    Document(&'a str),
}

pub(super) fn insert(
    conn: &Connection, doc: &str, entity: &str, page: i32, label: Label<'_>, body: &str,
) -> Result<()> {
    let (fallback, generated) = match label {
        Label::Imported(title) => (title, false),
        Label::Document(title) => (title, true),
    };
    // Resolve the live document in the same INSERT. SQLite adds one as an i64.
    conn.prepare_cached(
        "INSERT INTO aexus_fts(entity_kind,entity_id,study_set_id,document_id,page_index,title,body,tags)
         SELECT 'documentPage',?1,'',?2,?3,
            CASE WHEN ?3>=0 AND (?6 OR ?4=current_title)
                 THEN current_title||?7||(?3+1) ELSE ?4 END,?5,''
         FROM (SELECT coalesce((SELECT title FROM documents WHERE id=?2),?4) AS current_title)",
    )?.execute(params![entity, doc, page, fallback, body, generated, PAGE_SEPARATOR])?;
    Ok(())
}

pub(super) fn retitle_pages(
    conn: &Connection, id: &str, title: &str, previous: Option<&str>,
) -> Result<()> {
    for table in ["aexus_fts", "margin_fts"] {
        if table == "margin_fts" && !conn.query_row(
            "SELECT EXISTS(SELECT 1 FROM sqlite_master WHERE type='table' AND name='margin_fts')",
            [], |row| row.get::<_, bool>(0),
        )? { continue; }
        // Generated page IDs can also carry explicit chapter labels. A matching
        // previous document label is required before replacing the text.
        conn.execute(&format!(
            "UPDATE {table}
             SET title=?1 || CASE entity_kind WHEN 'documentPage' THEN ?4 ELSE ?5 END || (page_index+1)
             WHERE document_id=?2 AND {LOCAL_PAGE} AND (
                ({PAGE_KEY} AND title IN (?3,?3||?4||(page_index+1)))
                OR (entity_kind='ocrText' AND entity_id=document_id||'#ocr'||page_index
                    AND title IN (?3,?3||?5||(page_index+1))))"
        ), params![title, id, previous.unwrap_or(title), PAGE_SEPARATOR, OCR_SEPARATOR])?;
    }
    Ok(())
}

/// Only bare titles whose document and generated key still agree are provable.
/// A restore passes its pre-import high-water mark to leave existing rows untouched.
pub(crate) fn repair(conn: &Connection, after_rowid: i64) -> Result<()> {
    conn.execute(&format!(
        "UPDATE aexus_fts SET title=title||?2||(page_index+1)
         WHERE rowid>?1 AND {LOCAL_PAGE} AND {PAGE_KEY}
           AND EXISTS(SELECT 1 FROM documents d
                      WHERE d.id=aexus_fts.document_id AND d.title=aexus_fts.title)"
    ), params![after_rowid, PAGE_SEPARATOR])?;
    Ok(())
}
