use aexus_core::fold_export::{
    FoldExportError, FoldExportErrorKind, FoldExportPublication, FoldExportState, FoldExportSummary,
};
use serde::Serialize;

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct FoldExportJob {
    pub job_id: String,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum FoldJobErrorKind {
    Busy,
    JobUnavailable,
    HostUnavailable,
    Internal,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct FoldJobError {
    pub kind: FoldJobErrorKind,
    pub message: String,
}

impl FoldJobError {
    pub fn new(kind: FoldJobErrorKind, message: impl Into<String>) -> Self {
        Self { kind, message: message.into() }
    }
}

#[derive(Debug, Clone, Copy, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum FoldExportInternalKind {
    Internal,
}

#[derive(Debug, Clone, Serialize)]
#[serde(untagged)]
pub enum FoldExportFailure {
    Domain(FoldExportError),
    Internal { kind: FoldExportInternalKind, message: String },
}

#[derive(Debug, Clone, Serialize)]
#[serde(tag = "status", rename_all = "camelCase")]
pub enum FoldExportOutcome {
    Committed { summary: FoldExportSummary },
    Cancelled,
    Failed { error: FoldExportFailure, publication: FoldExportPublication },
}

impl FoldExportOutcome {
    pub fn from_domain(error: FoldExportError, publication: FoldExportPublication) -> Self {
        if error.kind == FoldExportErrorKind::Cancelled
            && publication == FoldExportPublication::NotPublished
        {
            Self::Cancelled
        } else {
            Self::Failed { error: FoldExportFailure::Domain(error), publication }
        }
    }

    pub fn internal_failure(
        message: impl Into<String>, publication: FoldExportPublication,
    ) -> Self {
        Self::Failed {
            error: FoldExportFailure::Internal {
                kind: FoldExportInternalKind::Internal,
                message: message.into(),
            },
            publication,
        }
    }

    pub fn terminal_state(&self) -> FoldExportState {
        match self {
            Self::Committed { .. } => FoldExportState::Committed,
            Self::Cancelled => FoldExportState::Cancelled,
            Self::Failed { .. } => FoldExportState::Failed,
        }
    }
}
