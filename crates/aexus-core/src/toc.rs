//! One source/effective outline contract for reader, CLI and document operations.
//!
//! These functions perform blocking file/database reads. Call them on the caller's
//! blocking executor, outside an `AexusDatabase::with_conn` closure. Reading an
//! outline never writes document payloads, settings or the persisted text index.

mod edit;
pub use edit::{
    capture_toc_snapshot, insert_toc_item, replace_toc_items, reset_toc, TocConflict, TocEditResult, TocSnapshot,
};
pub(crate) mod heuristic;
mod markdown;
mod source;
pub use source::{load_source_toc, load_source_toc_without_heuristic};
#[cfg(test)]
mod tests;

use crate::models::{AexusDocument, DocumentFormat, TocItem};
use crate::AexusDatabase;
use anyhow::Result;
use rusqlite::{params, Connection};
use serde::Deserialize;
use std::path::Path;

/// Resolve the workspace outline without changing source files or saved edits.
///
/// PDF virtual version-1 envelopes are authoritative, including empty items.
/// The cross-platform document payload historically stored a complete edited
/// outline, so an existing `custom_toc: Some([])` is also kept intact. When that
/// payload is absent, older documents receive the same source fallback as new
/// imports. Native legacy `custom_toc.<id>` entries are appended to source only;
/// they never repopulate or alter an existing complete payload outline.
pub fn effective_toc(
    db: &AexusDatabase,
    document: &AexusDocument,
) -> Result<Vec<TocItem>> {
    let workspace = WorkspaceToc::load(db, &document.id)?;
    resolve_with_source(document, workspace, || load_source_toc(db, document))
}

#[derive(Deserialize)]
struct VirtualEnvelope {
    version: u32,
    items: Vec<StoredTocItem>,
}

// Settings use the native Codable contract. Document payloads retain their
// existing tolerant DTO defaults, but missing fields invalidate an override.
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct StoredTocItem {
    id: String,
    title: String,
    page_index: i32,
    level: i32,
    #[serde(default)]
    anchor: Option<String>,
    children: Vec<StoredTocItem>,
}

impl StoredTocItem {
    fn into_item(self) -> TocItem {
        TocItem {
            id: self.id, title: self.title, page_index: self.page_index, level: self.level,
            anchor: self.anchor,
            children: self.children.into_iter().map(Self::into_item).collect(),
        }
    }
}

#[derive(Default)]
struct WorkspaceToc {
    virtual_items: Option<Vec<TocItem>>,
    custom_items: Vec<TocItem>,
}

impl WorkspaceToc {
    fn from_json(virtual_json: Option<&str>, custom_json: Option<&str>) -> Self {
        Self {
            virtual_items: virtual_json
                .and_then(|json| serde_json::from_str::<VirtualEnvelope>(json).ok())
                .filter(|envelope| envelope.version == 1)
                .map(|envelope| envelope.items.into_iter().map(StoredTocItem::into_item).collect()),
            custom_items: custom_json
                .and_then(|json| serde_json::from_str::<Vec<StoredTocItem>>(json).ok())
                .unwrap_or_default().into_iter().map(StoredTocItem::into_item).collect(),
        }
    }

    fn load(db: &AexusDatabase, document_id: &str) -> Result<Self> {
        db.with_conn(|connection| Self::load_in(connection, document_id))
    }

    fn load_in(connection: &Connection, document_id: &str) -> Result<Self> {
        let virtual_key = format!("virtual_toc.v1.{document_id}");
        let custom_key = format!("custom_toc.{document_id}");
        let mut statement = connection.prepare_cached(
            "SELECT key,value FROM app_kv WHERE key IN (?1,?2)",
        )?;
        let rows = statement.query_map(params![virtual_key, custom_key], |row| {
            Ok((row.get::<_, String>(0)?, row.get::<_, String>(1)?))
        })?;
        let (mut virtual_json, mut custom_json) = (None, None);
        for row in rows {
            let (key, value) = row?;
            if key == virtual_key {
                virtual_json = Some(value);
            } else {
                custom_json = Some(value);
            }
        }
        Ok(Self::from_json(virtual_json.as_deref(), custom_json.as_deref()))
    }
}

fn resolve_with_source(
    document: &AexusDocument,
    workspace: WorkspaceToc,
    source: impl FnOnce() -> Result<Vec<TocItem>>,
) -> Result<Vec<TocItem>> {
    if document.format == DocumentFormat::Pdf {
        if let Some(mut items) = workspace.virtual_items {
            normalize_pdf(&mut items, document.page_count, 0);
            return Ok(items);
        }
    }
    let mut items = if let Some(items) = &document.custom_toc {
        items.clone()
    } else {
        let mut items = source()?;
        if !workspace.custom_items.is_empty() {
            items.extend(workspace.custom_items);
            // Stable root sorting precedes clamping; children retain their order.
            items.sort_by_key(|item| item.page_index);
        }
        items
    };
    if document.format == DocumentFormat::Pdf {
        normalize_pdf(&mut items, document.page_count, 0);
    }
    Ok(items)
}

fn normalize_pdf(items: &mut [TocItem], page_count: i32, depth: i32) {
    let last_page = page_count.max(1) - 1;
    for item in items {
        item.page_index = item.page_index.clamp(0, last_page);
        item.level = depth;
        normalize_pdf(&mut item.children, page_count, depth.saturating_add(1));
    }
}

pub(crate) fn assign_source_ids(document_id: &str, items: &mut [TocItem]) {
    fn assign(document_id: &str, items: &mut [TocItem], parent: &str) {
        for (index, item) in items.iter_mut().enumerate() {
            let path = if parent.is_empty() {
                index.to_string()
            } else {
                format!("{parent}.{index}")
            };
            item.id = format!("source-toc:{document_id}:{path}");
            assign(document_id, &mut item.children, &path);
        }
    }
    assign(document_id, items, "");
}

/// Resolve under an existing connection/transaction without reacquiring the DB
/// mutex. Source parsing reads files only and cannot call back into this connection.
pub(crate) fn effective_toc_in(
    connection: &Connection,
    storage_root: &Path,
    document: &AexusDocument,
) -> Result<Vec<TocItem>> {
    let workspace = WorkspaceToc::load_in(connection, &document.id)?;
    resolve_with_source(document, workspace, || source::load(storage_root, document, true))
}
