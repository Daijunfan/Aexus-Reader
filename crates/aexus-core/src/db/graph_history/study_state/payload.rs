use crate::models::StudySet;
use anyhow::{Context, Result};
use rusqlite::Connection;

const KNOWN: &[&str] = &[
    "id", "title", "documentIDs", "activeDocumentID", "layoutStyle", "splitOrientation",
    "splitRatio", "viewMode", "autoAddToMindMap", "autoInsertAsChild", "excerptInsertionMode",
    "autoOcr", "autoOCR",
    "folderID", "tags", "isPinned", "isTrashed", "createdAt", "updatedAt",
    "inkLayersByDocument", "attachedNotebooks",
];

pub(super) fn same_business(left: &str, a: &StudySet, right: &str, b: &StudySet) -> Result<bool> {
    let known = a.id == b.id && a.title == b.title && a.layout_style == b.layout_style
        && a.auto_add_to_mind_map == b.auto_add_to_mind_map
        && a.excerpt_insertion_mode == b.excerpt_insertion_mode && a.auto_ocr == b.auto_ocr
        && a.folder_id == b.folder_id && a.tags == b.tags && a.is_pinned == b.is_pinned
        && a.is_trashed == b.is_trashed && a.created_at.to_bits() == b.created_at.to_bits();
    Ok(known && super::raw::same_except(left, right, KNOWN)?)
}

pub(super) fn field<'a>(fields: &std::collections::BTreeMap<String, &'a str>, key: &str) -> Option<&'a str> {
    fields.get(key).copied()
}

/// Patch only named domain fields. SQLite retains unknown numeric tokens in the original JSON.
pub(super) fn patch(conn: &Connection, raw: &str, path: &str, value: Option<&str>) -> Result<String> {
    match value {
        Some(value) => Ok(conn.query_row(
            "SELECT json_set(?1,?2,json(?3))", [raw, path, value], |row| row.get(0),
        )?),
        None => Ok(conn.query_row(
            "SELECT json_remove(?1,?2)", [raw, path], |row| row.get(0),
        )?),
    }
}

pub(super) fn clock(raw: &str) -> Result<f64> {
    let fields = super::raw::object(raw)?;
    field(&fields, "updatedAt").context("Study timestamp is missing")?
        .parse::<f64>().context("Study timestamp is invalid")
}
