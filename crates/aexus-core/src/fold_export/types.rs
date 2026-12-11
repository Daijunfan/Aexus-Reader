use serde::{Deserialize, Serialize};
use std::path::PathBuf;
use uuid::Uuid;

fn default_scale() -> f64 { 2.0 }

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct FoldExportRequest {
    #[serde(rename = "documentID")]
    pub document_id: String,
    #[serde(rename = "studySetID", default)]
    pub study_set_id: Option<String>,
    #[serde(rename = "foldID", default)]
    pub fold_id: Option<Uuid>,
    pub output_path: PathBuf,
    #[serde(default = "default_scale")]
    pub scale: f64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct FoldExportSummary {
    #[serde(rename = "documentID")]
    pub document_id: String,
    #[serde(rename = "studySetID")]
    pub study_set_id: Option<String>,
    #[serde(rename = "foldID")]
    pub fold_id: Option<Uuid>,
    pub output_path: PathBuf,
    pub page_count: usize,
    pub pixel_width: Option<u32>,
    pub pixel_height: Option<u32>,
    pub byte_size: u64,
    pub included_note_count: usize,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum FoldExportErrorKind {
    InvalidRequest,
    Unavailable,
    Conflict,
    ProtectedPath,
    LimitExceeded,
    Cancelled,
    AlreadyStarted,
    Io,
    Pdf,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, thiserror::Error)]
#[error("{message}")]
#[serde(rename_all = "camelCase")]
pub struct FoldExportError {
    pub kind: FoldExportErrorKind,
    pub message: String,
}

impl FoldExportError {
    pub(super) fn new(kind: FoldExportErrorKind, message: impl Into<String>) -> Self {
        Self { kind, message: message.into() }
    }

    pub(super) fn cancelled() -> Self {
        Self::new(FoldExportErrorKind::Cancelled, "Export cancelled before publication")
    }

    pub(super) fn from_anyhow(error: anyhow::Error) -> Self {
        if let Some(error) = error.downcast_ref::<Self>() { return error.clone(); }
        let kind = if error.downcast_ref::<std::io::Error>().is_some()
            || error.downcast_ref::<rusqlite::Error>().is_some()
        {
            FoldExportErrorKind::Io
        } else {
            FoldExportErrorKind::Pdf
        };
        Self::new(kind, format!("{error:#}"))
    }
}

pub(super) fn require(
    condition: bool, kind: FoldExportErrorKind, message: impl Into<String>,
) -> anyhow::Result<()> {
    if !condition { return Err(FoldExportError::new(kind, message).into()); }
    Ok(())
}
