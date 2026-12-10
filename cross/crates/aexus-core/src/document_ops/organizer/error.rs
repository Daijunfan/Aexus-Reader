use serde::Serialize;
use std::fmt;

pub type OrganizerResult<T> = Result<T, OrganizerError>;

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum OrganizerErrorCode {
    Expired,
    Conflict,
    InvalidRequest,
    Unavailable,
    Storage,
}

#[derive(Debug, Serialize)]
pub struct OrganizerError {
    pub code: OrganizerErrorCode,
    pub message: String,
}

impl OrganizerError {
    pub(super) fn expired() -> Self {
        Self { code: OrganizerErrorCode::Expired, message: "整理来源已关闭或过期，请重新选择".into() }
    }

    pub(super) fn conflict(message: impl Into<String>) -> Self {
        Self { code: OrganizerErrorCode::Conflict, message: message.into() }
    }

    pub(super) fn invalid(message: impl Into<String>) -> Self {
        Self { code: OrganizerErrorCode::InvalidRequest, message: message.into() }
    }

    pub(super) fn unavailable(message: impl Into<String>) -> Self {
        Self { code: OrganizerErrorCode::Unavailable, message: message.into() }
    }

    pub(super) fn storage(message: impl Into<String>) -> Self {
        Self { code: OrganizerErrorCode::Storage, message: message.into() }
    }
}

impl fmt::Display for OrganizerError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(&self.message)
    }
}

impl std::error::Error for OrganizerError {}

impl From<rusqlite::Error> for OrganizerError {
    fn from(error: rusqlite::Error) -> Self { Self::storage(error.to_string()) }
}

impl From<std::io::Error> for OrganizerError {
    fn from(error: std::io::Error) -> Self { Self::storage(error.to_string()) }
}

impl From<serde_json::Error> for OrganizerError {
    fn from(error: serde_json::Error) -> Self { Self::storage(error.to_string()) }
}

// Preserve domain failures across the shared database transaction wrapper.
impl From<anyhow::Error> for OrganizerError {
    fn from(error: anyhow::Error) -> Self {
        error.downcast::<Self>().unwrap_or_else(|other| Self::storage(other.to_string()))
    }
}
