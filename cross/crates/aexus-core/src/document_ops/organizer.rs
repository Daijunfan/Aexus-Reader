//! Ordered create/append with source capabilities and typed, transaction-bound regions.
mod error;
mod fingerprint;
mod plan;
mod regions;
mod types;
mod vault;
#[cfg(test)]
mod tests;

pub use error::{OrganizerError, OrganizerErrorCode, OrganizerResult};
pub use types::*;

use crate::{AexusDatabase, AexusDocument};
use rusqlite::{Connection, TransactionBehavior};

fn transaction<T>(
    db: &AexusDatabase, behavior: TransactionBehavior,
    operation: impl FnOnce(&Connection) -> OrganizerResult<T>,
) -> OrganizerResult<T> {
    db.with_conn(|conn| {
        let tx = conn.transaction_with_behavior(behavior)?;
        vault::open(&tx)?;
        let result = operation(&tx)?;
        tx.commit()?;
        Ok(result)
    }).map_err(OrganizerError::from)
}

/// Call when presenting the source, not as an implicit retry at save time.
pub fn prepare_organizer_source(
    db: &AexusDatabase, document_id: &str, owner_study_set_id: &str,
    pending: &[OrganizerPendingRegion],
) -> OrganizerResult<OrganizerSourceSnapshot> {
    transaction(db, TransactionBehavior::Deferred, |conn| {
        let source = fingerprint::capture(conn, document_id, owner_study_set_id)?;
        let drafts = regions::prepare_pending(conn, owner_study_set_id, &source.document, pending)?;
        if !drafts.is_empty() { source.fingerprint.verify_files()?; }
        vault::issue(conn, owner_study_set_id, source, drafts)
    })
}

/// Closing a draft after a successful submission or connection change is harmless.
pub fn close_organizer_source(
    db: &AexusDatabase, guard: &OrganizerSourceGuard,
) -> OrganizerResult<()> {
    transaction(db, TransactionBehavior::Deferred, |conn| vault::close(conn, guard))
}

/// The output remains owned by TempPath until the write and guard consumption
/// commit together. Even a late validation or COMMIT failure cleans it up.
pub fn apply_organizer_batch(
    db: &AexusDatabase, batch: &OrganizerBatch,
) -> OrganizerResult<AexusDocument> {
    let mut published = None;
    let managed = db.managed_documents_dir();
    let document = transaction(db, TransactionBehavior::Immediate, |conn| {
        let plan = plan::build(conn, batch)?;
        let action = if plan.target.is_some() { "append" } else { "create" };
        let response = super::handle(
            conn, &managed, action, plan.target.as_deref(), &plan.options, Some(plan.pages), &mut published,
        );
        // Verify captured paths, not the new path of a target that was also a source.
        for verified in plan.guards.values() {
            verified.source.fingerprint.verify_files()?;
        }
        let document: AexusDocument = serde_json::from_value(response?)?;
        for guard in plan.guards.keys() { vault::close(conn, guard)?; }
        Ok(document)
    })?;
    if let Some(mut file) = published { file.disable_cleanup(true); }
    Ok(document)
}
