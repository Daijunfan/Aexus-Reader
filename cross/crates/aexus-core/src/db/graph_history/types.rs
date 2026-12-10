use crate::models::{MindMapLayoutStyle, StudySet};
use aexus_mind::Workbook;
use serde::{Deserialize, Serialize};

/// A Core-created editor lifetime, bound to one live database connection and study.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(transparent)]
pub struct StudyHistoryScope(pub(super) String);

impl StudyHistoryScope {
    pub fn as_str(&self) -> &str { &self.0 }
}

/// An opaque handle for one current history endpoint. Replaced after coalescing or replay.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(transparent)]
pub struct StudyHistoryToken(pub(super) String);

impl StudyHistoryToken {
    pub fn as_str(&self) -> &str { &self.0 }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum HistoryDirection {
    Undo,
    Redo,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct StudyNativeTitleExpectation {
    pub node_id: String,
    pub title: String,
}

pub(super) const LAYOUT_GROUP: &str = "layout";

#[derive(Clone, Copy, PartialEq, Eq)]
pub(super) enum EntryKind {
    Graph,
    Layout,
}

impl EntryKind {
    pub(super) fn from_group(group: &str) -> Self {
        if group == LAYOUT_GROUP { Self::Layout } else { Self::Graph }
    }
}

/// Each recorded edit belongs to one explicit frontend history boundary.
/// View selection is deliberately limited to the active sheet and creates no entry.
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "camelCase", rename_all_fields = "camelCase")]
pub enum StudyHistoryEdit {
    CardTitle {
        sheet_id: String,
        topic_id: String,
        expected_title: String,
        expected_native: Option<StudyNativeTitleExpectation>,
        next_title: String,
    },
    Workbook {
        source: Box<Workbook>,
        workbook: Box<Workbook>,
        history_group_id: String,
    },
    Layout {
        expected_style: MindMapLayoutStyle,
        style: MindMapLayoutStyle,
    },
    SetActiveSheet {
        sheet_id: String,
    },
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct StudyHistoryCommit {
    pub token: StudyHistoryToken,
    pub coalesced: bool,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct RecordedWorkbookCommit {
    pub revision: i64,
    pub workbook: Workbook,
    /// Present only for Layout saves and replays; null leaves the consumer's Study unchanged.
    pub study: Option<StudySet>,
    pub history: Option<StudyHistoryCommit>,
}

/// Stable error categories for the IPC adapter; callers never parse display text.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, thiserror::Error)]
#[serde(tag = "code", rename_all = "camelCase")]
pub enum StudyHistoryError {
    #[error("编辑历史已过期")]
    Expired,
    #[error("编辑历史作用域已达到容量上限")]
    CapacityExceeded,
    #[error("历史凭据不属于当前编辑器")]
    ScopeMismatch,
    #[error("历史凭据已被更新的回执替代")]
    Superseded,
    #[error("工作簿版本冲突：预期 {expected}，实际 {actual}")]
    RevisionConflict { expected: i64, actual: i64 },
    #[error("历史涉及的记录已由其他操作修改")]
    RowConflict { table: String, key: String },
    #[error("无效的历史编辑：{message}")]
    InvalidEdit { message: String },
    #[error("历史操作未能完成：{message}")]
    Storage { message: String },
}

impl From<anyhow::Error> for StudyHistoryError {
    fn from(error: anyhow::Error) -> Self {
        match error.downcast::<Self>() {
            Ok(error) => error,
            Err(error) => Self::Storage { message: error.to_string() },
        }
    }
}

pub type StudyHistoryResult<T> = std::result::Result<T, StudyHistoryError>;
