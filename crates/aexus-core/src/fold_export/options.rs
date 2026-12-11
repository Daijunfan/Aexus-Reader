use super::types::{FoldExportError, FoldExportErrorKind};
use std::path::Path;

#[derive(Clone, Copy, PartialEq, Eq)]
pub(super) enum Format { Pdf, Png }

pub(super) fn format(path: &Path) -> Result<Format, FoldExportError> {
    match path.extension().and_then(|extension| extension.to_str()).map(str::to_ascii_lowercase).as_deref() {
        Some("pdf") => Ok(Format::Pdf),
        Some("png") => Ok(Format::Png),
        _ => Err(FoldExportError::new(
            FoldExportErrorKind::InvalidRequest, "Select .pdf or .png as output",
        )),
    }
}

/// Pure CLI preflight: preserve extension-before-scale error order before resolving selectors.
pub fn validate_options(output_path: &Path, scale: f64) -> Result<(), FoldExportError> {
    format(output_path)?;
    if !scale.is_finite() || scale <= 0.0 || !(scale as f32).is_finite() {
        return Err(FoldExportError::new(
            FoldExportErrorKind::InvalidRequest, "Scale must be positive and finite",
        ));
    }
    if output_path.to_str().is_none() {
        return Err(FoldExportError::new(
            FoldExportErrorKind::InvalidRequest, "Output path must be valid UTF-8",
        ));
    }
    Ok(())
}
