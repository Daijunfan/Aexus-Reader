//! Optimistic outline edits publish document metadata and workspace settings together.

mod outline;
mod snapshot;
mod storage;

#[cfg(test)]
mod tests;

pub use snapshot::{capture_toc_snapshot, TocSnapshot};

use super::load_source_toc_without_heuristic;
use crate::models::{AexusDocument, TocItem};
use crate::AexusDatabase;
use anyhow::{ensure, Result};
use serde::Serialize;

const CONFLICT: &str = "文档或目录已更新，请刷新后重试";

/// The persisted document or outline no longer matches the captured editing state.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct TocConflict;

impl std::fmt::Display for TocConflict {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        formatter.write_str(CONFLICT)
    }
}

impl std::error::Error for TocConflict {}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct TocEditResult {
    pub document: AexusDocument,
    pub items: Vec<TocItem>,
}

/// Insert a root leaf into the effective outline, rejecting stale document or TOC state.
///
/// This performs blocking reads and may open the source document. Call it on the
/// host's blocking worker, outside an existing database lock or transaction.
pub fn insert_toc_item(
    db: &AexusDatabase,
    document_id: &str,
    expected_updated_at: f64,
    title: String,
    page_index: i32,
) -> Result<TocEditResult> {
    let title = title.trim();
    ensure!(!title.is_empty(), "目录标题不能为空");
    ensure!(expected_updated_at.is_finite(), "文档修改时间无效");

    let captured = storage::Snapshot::capture(db, document_id, expected_updated_at)?;
    ensure!(
        page_index >= 0 && page_index < captured.document.page_count,
        "页码超出范围"
    );
    let mut items = outline::effective_items(db, &captured)?;
    items.push(TocItem {
        id: uuid::Uuid::new_v4().to_string(),
        title: title.to_owned(),
        page_index,
        level: 0,
        anchor: None,
        children: Vec::new(),
    });
    items.sort_by_key(|item| item.page_index);
    let prepared = outline::PreparedEdit::replace(&captured, items)?;
    storage::publish(db, &captured, prepared)
}

/// Publish a complete edited tree against the exact snapshot used for editing.
///
/// Empty trees are authoritative. Root/child order is retained; PDF coordinates
/// and levels follow the same normalization as effective outline reads. This starts
/// its own IMMEDIATE transaction; call it outside an existing database lock.
pub fn replace_toc_items(
    db: &AexusDatabase,
    snapshot: TocSnapshot,
    items: Vec<TocItem>,
) -> Result<TocEditResult> {
    let prepared = outline::PreparedEdit::replace(&snapshot.captured, items)?;
    storage::publish(db, &snapshot.captured, prepared)
}

/// Restore only the physical document's native outline, without heuristic fallback.
///
/// Source reads happen outside the database lock. An empty native PDF outline is
/// published as an explicit empty version-1 override, retaining legacy settings.
pub fn reset_toc(
    db: &AexusDatabase,
    document_id: &str,
    expected_updated_at: f64,
) -> Result<TocEditResult> {
    ensure!(expected_updated_at.is_finite(), "文档修改时间无效");
    let captured = storage::Snapshot::capture(db, document_id, expected_updated_at)?;
    let items = load_source_toc_without_heuristic(db, &captured.document)?;
    let prepared = outline::PreparedEdit::replace(&captured, items)?;
    storage::publish(db, &captured, prepared)
}
