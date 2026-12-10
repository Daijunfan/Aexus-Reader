use super::super::types::{require, FoldExportErrorKind};
use super::{files, AexusDatabase, PdfExportWork, SourceFiles};
use anyhow::{Context, Result};
use std::fs;
use std::path::Path;

pub(super) fn copy_image(
    storage_root: &Path, stage: &AexusDatabase, raw: &str,
    sources: &mut SourceFiles, work: &PdfExportWork,
) -> Result<String> {
    let path = Path::new(raw);
    let source = if path.is_absolute() || path.starts_with("~")
        || path.starts_with("Media") || path.starts_with("ManagedDocuments")
    {
        files::absolute_source(storage_root, raw)?
    } else {
        storage_root.join("Media").join(path)
    };
    let source = fs::canonicalize(source)?;
    let media = files::locator(&storage_root.join("Media"))?;
    let managed = files::locator(&storage_root.join("ManagedDocuments"))?;
    require(source.starts_with(&media) || source.starts_with(&managed),
        FoldExportErrorKind::ProtectedPath, "note image outside library")?;
    sources.remember(&source)?;
    work.check()?;
    let target = stage.media_dir().join(format!("fold-{}", uuid::Uuid::new_v4()));
    files::copy_file(&source, &target, work)?;
    Ok(target.to_str().context("Invalid temporary image path")?.to_owned())
}
