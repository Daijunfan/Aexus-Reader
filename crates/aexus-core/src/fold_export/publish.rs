use super::control::FoldExportControl;
use super::destination::Destination;
use super::files::SourceFiles;
use super::types::{require, FoldExportErrorKind, FoldExportSummary};
use crate::db::AexusDatabase;
use crate::pdf_engine::PdfExportWork;
use anyhow::Result;
use tempfile::NamedTempFile;

/// Every fallible preparation, flush, source check and receipt serialization
/// precedes the cancel/publish CAS. This is atomic file replacement, not a
/// transaction spanning SQLite and an adversarially changing filesystem.
pub(super) fn commit(
    db: &AexusDatabase, staged: NamedTempFile, destination: &Destination,
    sources: &SourceFiles, mut summary: FoldExportSummary,
    work: &PdfExportWork, control: &FoldExportControl,
) -> Result<FoldExportSummary> {
    work.check()?;
    staged.as_file().sync_all()?;
    work.check()?;
    summary.byte_size = staged.as_file().metadata()?.len();
    require(summary.byte_size > 0, FoldExportErrorKind::Pdf, "Empty folded output")?;
    summary.output_path.clone_from(&destination.path);
    serde_json::to_value(&summary)?;
    sources.verify(work)?;
    destination.recheck(db)?;
    work.check()?;
    control.try_begin_publish()?;
    crate::pdf_engine::evict_document(&destination.path);
    staged.persist(&destination.path).map_err(|error| error.error)?;
    control.committed();
    Ok(summary)
}

#[cfg(test)]
mod tests;
