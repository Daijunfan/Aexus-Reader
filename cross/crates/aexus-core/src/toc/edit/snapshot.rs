use super::outline::effective_items;
use super::storage::Snapshot;
use crate::models::{AexusDocument, TocItem};
use crate::AexusDatabase;
use anyhow::Result;
use rusqlite::Connection;

/// A document, its effective outline, and the exact persisted state used to resolve it.
///
/// Fields are private so callers cannot manufacture or substitute the validation
/// state. Source reads use this captured document and these captured settings.
#[derive(Debug)]
pub struct TocSnapshot {
    pub(super) captured: Snapshot,
    items: Vec<TocItem>,
}

impl TocSnapshot {
    pub fn document(&self) -> &AexusDocument {
        &self.captured.document
    }

    pub fn items(&self) -> &[TocItem] {
        &self.items
    }

    /// Validate inside the same transaction that will apply the dependent write.
    ///
    /// Call this in an existing `AexusDatabase::with_transaction` closure, before
    /// importing or mutating other records. It performs no source/file reads and
    /// takes no database mutex. An autocommit connection is rejected.
    pub fn check_in(&self, conn: &Connection) -> Result<()> {
        self.captured.check_in(conn)
    }
}

/// Capture document/settings together, then resolve their effective outline outside the lock.
///
/// Both the indexed and payload document must be outside the trash.
/// Resolution never re-reads the settings, so an interleaved A-to-B-to-A setting
/// change cannot pair A's validation state with an outline resolved from B.
pub fn capture_toc_snapshot(db: &AexusDatabase, document_id: &str) -> Result<TocSnapshot> {
    let captured = Snapshot::read(db, document_id)?;
    let items = effective_items(db, &captured)?;
    Ok(TocSnapshot { captured, items })
}
