//! Atomic edits to one saved PDF fold, independent of reading progress and other folds.
//!
//! Call these synchronous services on a background worker. Preview expansion belongs
//! to the caller's local view state and is not part of this persistence contract.

use crate::models::{AexusDocument, PdfReadingFold};
use crate::AexusDatabase;
use anyhow::{ensure, Result};
use serde::{Deserialize, Serialize};

mod source;
mod storage;

const GUARD_VERSION: u8 = 1;
// Native AexusPDFReadingFolds.swift validates this minimum in its save transaction.
const MINIMUM_BAND_LENGTH: f64 = 0.005;

/// A captured source or selected fold changed. Refresh before offering another edit.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct FoldConflict;

impl std::fmt::Display for FoldConflict {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        formatter.write_str("折叠范围已在另一处修改，请重新调整")
    }
}

impl std::error::Error for FoldConflict {}

/// Return this opaque value unchanged when saving or removing the selected fold.
///
/// The JSON-bearing fields are strings so an IPC client cannot round unknown u64
/// values or filesystem timestamps through a JavaScript number. This is a
/// concurrency guard, not an authorization credential.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct FoldEditGuard {
    version: u8,
    #[serde(rename = "documentID")]
    document_id: String,
    #[serde(rename = "foldID")]
    fold_id: String,
    source: String,
    previous_fold: Option<String>,
    file_stamp: String,
}

impl FoldEditGuard {
    pub fn document_id(&self) -> &str {
        &self.document_id
    }

    pub fn fold_id(&self) -> &str {
        &self.fold_id
    }

    fn validate(&self) -> Result<()> {
        ensure!(self.version == GUARD_VERSION, "unsupported fold guard version");
        ensure!(!self.document_id.trim().is_empty(), "missing document ID");
        ensure!(!self.fold_id.trim().is_empty(), "missing fold ID");
        Ok(())
    }
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct FoldSnapshot {
    pub document: AexusDocument,
    pub expected: FoldEditGuard,
}

/// Capture an existing fold, or the absence of a caller-generated new fold ID.
///
/// Source identity includes the complete persisted virtual PDF layout. Stable
/// missing files remain editable for offline libraries. Filesystem stamps detect
/// observed replacement, appearance and disappearance; they are not a transaction
/// shared with SQLite and cannot exclude every external in-place file race.
pub fn capture_fold_snapshot(
    db: &AexusDatabase,
    document_id: &str,
    fold_id: &str,
) -> Result<FoldSnapshot> {
    ensure!(!document_id.trim().is_empty(), "missing document ID");
    ensure!(!fold_id.trim().is_empty(), "missing fold ID");
    storage::capture(db, document_id, fold_id)
}

/// Replace the selected fold's complete bands while retaining its chapter identity.
///
/// Unknown members of an existing fold are retained. A new fold ID or chapter ID
/// collision fails instead of replacing another fold. Capture that existing fold
/// explicitly to edit it. Supplied bands are neither clamped nor merged.
pub fn upsert_fold(
    db: &AexusDatabase,
    expected: &FoldEditGuard,
    fold: PdfReadingFold,
) -> Result<AexusDocument> {
    expected.validate()?;
    ensure!(storage::same_id(&fold.id, &expected.fold_id), "fold ID does not match guard");
    storage::edit(db, expected, Some(fold))
}

/// Remove exactly the captured fold. A missing or changed target is a conflict.
pub fn remove_fold(db: &AexusDatabase, expected: &FoldEditGuard) -> Result<AexusDocument> {
    expected.validate()?;
    ensure!(expected.previous_fold.is_some(), FoldConflict);
    storage::edit(db, expected, None)
}

#[cfg(test)]
mod tests;
