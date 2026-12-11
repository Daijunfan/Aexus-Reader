//! Shared folded PDF / long-image export from one frozen library snapshot.
//!
//! Cancellation is cooperative between stages, pages, bands and bounded IO/PNG
//! batches. A queued or executing synchronous PDFium call cannot be interrupted.
//! Output publication and cancellation contend on one atomic state transition.
//! PNG and raster budgets are cross-platform engineering limits, not PDFKit limits.
mod budget;
mod control;
mod destination;
mod files;
mod notes;
mod options;
mod pipeline;
mod plan;
mod png;
mod publish;
mod raster;
mod snapshot;
mod text;
mod types;

pub use control::{FoldExportCancelResult, FoldExportControl, FoldExportPublication, FoldExportState};
pub use options::validate_options;
pub use types::{FoldExportError, FoldExportErrorKind, FoldExportRequest, FoldExportSummary};

use crate::db::AexusDatabase;

/// Consumes a control once. A successful receipt is serializable and is returned
/// only after atomic destination replacement; the original library is read-only.
pub fn export(
    db: &AexusDatabase, request: &FoldExportRequest, control: &FoldExportControl,
) -> Result<FoldExportSummary, FoldExportError> {
    let running = control.begin()?;
    running.finish(pipeline::run(db, request, control).map_err(FoldExportError::from_anyhow))
}

#[cfg(test)]
mod fixtures;
#[cfg(test)]
mod tests;
