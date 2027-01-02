//! Generated page labels share the same spelling across initial indexing, renames and repair.
use anyhow::Result;
use rusqlite::{params, Connection, OptionalExtension};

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
    let current_title: Option<String> = conn
        .prepare_cached("SELECT title FROM documents WHERE id = ?1")?
        .query_row([doc], |row| row.get(0))
        .optional()?;
    let current = current_title.as_deref().unwrap_or(fallback);
    let raw_title = if page >= 0 && (generated || fallback == current) {
        format!("{current}{PAGE_SEPARATOR}{}", i64::from(page) + 1)
    } else {
        fallback.to_owned()
    };
    let title = crate::search::space_cjk_latin_boundaries(&raw_title);
    conn.prepare_cached(
        "INSERT INTO aexus_fts(entity_kind,entity_id,study_set_id,document_id,page_index,title,body,tags)
         VALUES('documentPage',?1,'',?2,?3,?4,?5,'')",
    )?.execute(params![entity, doc, page, title.as_ref(), body])?;
    Ok(())
}

pub(super) fn retitle_pages(
    conn: &Connection, id: &str, title: &str, previous: Option<&str>,
) -> Result<()> {
    let projected_title = crate::search::space_cjk_latin_boundaries(title);
    let prev_raw = previous.unwrap_or(title);
    let prev_projected = crate::search::space_cjk_latin_boundaries(prev_raw);
    for table in ["aexus_fts", "margin_fts"] {
        if table == "margin_fts" && !conn.query_row(
            "SELECT EXISTS(SELECT 1 FROM sqlite_master WHERE type='table' AND name='margin_fts')",
            [], |row| row.get::<_, bool>(0),
        )? { continue; }
        // Generated page IDs can also carry explicit chapter labels. A matching
        // previous document label is required before replacing the text.
        conn.execute(&format!(
            "UPDATE {table}
             SET title=?1 || CASE entity_kind WHEN 'documentPage' THEN ?5 ELSE ?6 END || (page_index+1)
             WHERE document_id=?2 AND {LOCAL_PAGE} AND (
                ({PAGE_KEY} AND title IN (?3,?3||?5||(page_index+1),?4,?4||?5||(page_index+1)))
                OR (entity_kind='ocrText' AND entity_id=document_id||'#ocr'||page_index
                    AND title IN (?3,?3||?6||(page_index+1),?4,?4||?6||(page_index+1))))"
        ), params![
            projected_title.as_ref(),
            id,
            prev_raw,
            prev_projected.as_ref(),
            PAGE_SEPARATOR,
            OCR_SEPARATOR
        ])?;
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
