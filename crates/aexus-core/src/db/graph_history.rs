mod capture;
mod continuation;
mod edit;
mod replay;
mod store;
mod study_state;
mod types;
#[cfg(test)]
mod tests;

pub use types::{
    HistoryDirection, RecordedWorkbookCommit, StudyHistoryCommit, StudyHistoryEdit,
    StudyHistoryError, StudyHistoryResult, StudyHistoryScope, StudyHistoryToken,
    StudyNativeTitleExpectation,
};

use self::types::{EntryKind, LAYOUT_GROUP};
use super::{
    excerpt_capture, excerpt_merge, excerpt_ops, history, read_workbook,
    rows::write_recorded_workbook, AexusDatabase,
};
use crate::{excerpt::ExcerptPlacement, models::Excerpt};
use aexus_mind::Workbook;
use anyhow::{Context, Result};
use history::rows::{self, RowEncoding};
use rusqlite::{Connection, OptionalExtension};
use serde_json::json;

const WORKBOOK_TABLE: &str = "study_mind_maps";

fn workbook_key(study: &str) -> String { json!({"study_set_id": study}).to_string() }

fn current_workbook(conn: &Connection, study: &str, expected: Option<i64>) -> Result<(i64, Workbook)> {
    let active: Option<bool> = conn.query_row(
        "SELECT is_trashed=0 FROM study_sets WHERE id=?1", [study], |row| row.get(0),
    ).optional()?;
    if active != Some(true) {
        return Err(StudyHistoryError::InvalidEdit { message: "学习集不存在或已在废纸篓中".into() }.into());
    }
    let (revision, workbook) = read_workbook(conn, study)?.ok_or_else(|| {
        StudyHistoryError::InvalidEdit { message: "请先载入学习集工作簿，再开启编辑历史".into() }
    })?;
    if let Some(expected) = expected {
        if revision != expected {
            return Err(StudyHistoryError::RevisionConflict { expected, actual: revision }.into());
        }
    }
    if workbook.sheets.is_empty() {
        return Err(StudyHistoryError::InvalidEdit { message: "工作簿没有有效工作表".into() }.into());
    }
    Ok((revision, workbook))
}

fn next_revision(revision: i64) -> Result<i64> {
    revision.checked_add(1).ok_or_else(|| {
        StudyHistoryError::InvalidEdit { message: "工作簿版本超出范围".into() }.into()
    })
}

fn canonical_receipt(
    conn: &Connection, study: &str, revision: i64, history: Option<StudyHistoryCommit>,
) -> Result<RecordedWorkbookCommit> {
    let (actual, workbook) = read_workbook(conn, study)?.context("已保存工作簿不存在")?;
    anyhow::ensure!(actual == revision, "工作簿保存后版本不一致");
    Ok(RecordedWorkbookCommit { revision, workbook, study: None, history })
}

fn record(
    conn: &Connection,
    scope: &StudyHistoryScope,
    study: &str,
    group_key: &str,
    coalesce_with: Option<&StudyHistoryToken>,
    write: impl FnOnce() -> Result<i64>,
) -> Result<RecordedWorkbookCommit> {
    let kind = EntryKind::from_group(group_key);
    let cli_context = history::capture::pause_cli(conn)?;
    capture::begin(conn, study, kind)?;
    let revision = write()?;
    let changes = capture::finish(conn, study)?;
    let mut receipt = canonical_receipt(conn, study, revision, None)?;
    if kind == EntryKind::Layout { receipt.study = Some(study_state::read(conn, study)?); }
    receipt.history = store::publish(conn, scope, group_key, &changes, coalesce_with)?;
    history::capture::resume_cli(conn, cli_context)?;
    Ok(receipt)
}

impl AexusDatabase {
    /// Start one editor lifetime after its study workbook has been materialized.
    pub fn open_study_history(&self, study_set_id: &str) -> StudyHistoryResult<StudyHistoryScope> {
        self.with_transaction(|conn| {
            current_workbook(conn, study_set_id, None)?;
            store::open(conn, study_set_id)
        }).map_err(Into::into)
    }

    pub fn close_study_history(&self, scope: &StudyHistoryScope) -> StudyHistoryResult<()> {
        self.with_transaction(|conn| store::close(conn, scope)).map_err(Into::into)
    }

    /// Capture only this transaction's actual domain writes, then return its canonical graph.
    /// An unchanged intent leaves the revision, history and redo branch untouched.
    pub fn save_study_workbook_recorded(
        &self,
        scope: &StudyHistoryScope,
        edit: &StudyHistoryEdit,
        expected_revision: i64,
        coalesce_with: Option<&StudyHistoryToken>,
    ) -> StudyHistoryResult<RecordedWorkbookCommit> {
        self.with_transaction(|conn| {
            let study = store::study(conn, scope)?;
            let (revision, current) = current_workbook(conn, &study, Some(expected_revision))?;
            let prepared = edit::prepare(conn, &study, &current, edit)?;
            match prepared {
                edit::PreparedEdit::Record { changed: false, .. }
                | edit::PreparedEdit::View { changed: false, .. } => {
                    Ok(RecordedWorkbookCommit { revision, workbook: current, study: None, history: None })
                }
                edit::PreparedEdit::View { active_sheet, .. } => {
                    let key = workbook_key(&study);
                    let before = rows::read(conn, WORKBOOK_TABLE, &key, RowEncoding::Exact)?
                        .context("缺少已验证工作簿")?;
                    let cli_context = history::capture::pause_cli(conn)?;
                    let revision = next_revision(revision)?;
                    edit::update_active_sheet(conn, &study, &active_sheet, revision)?;
                    let actual = rows::read(conn, WORKBOOK_TABLE, &key, RowEncoding::Exact)?
                        .context("缺少已更新工作簿")?;
                    store::rebase_workbook(conn, scope, &key, &before, &actual)?;
                    let receipt = canonical_receipt(conn, &study, revision, None)?;
                    history::capture::resume_cli(conn, cli_context)?;
                    Ok(receipt)
                }
                edit::PreparedEdit::Record { workbook, group_key, .. } => {
                    record(conn, scope, &study, &group_key, coalesce_with, || {
                        write_recorded_workbook(conn, &study, &workbook, revision)
                    })
                }
                edit::PreparedEdit::Layout { expected_style, style } => {
                    if coalesce_with.is_some() {
                        return Err(StudyHistoryError::InvalidEdit {
                            message: "布局操作必须保留独立历史边界".into(),
                        }.into());
                    }
                    record(conn, scope, &study, LAYOUT_GROUP, None, || {
                        super::study_layout::set_study_graph_layout_in(
                            conn, &study, revision, expected_style, style,
                        ).map(|(_, revision)| revision)
                    })
                }
            }
        }).map_err(Into::into)
    }

    /// Restore a Core-owned entry. Validation, raw row replay, indexing and token movement
    /// share the same transaction; the caller moves its local stack only after adoption.
    pub fn restore_study_history(
        &self,
        scope: &StudyHistoryScope,
        token: &StudyHistoryToken,
        direction: HistoryDirection,
        expected_revision: i64,
    ) -> StudyHistoryResult<RecordedWorkbookCommit> {
        self.with_transaction(|conn| {
            replay::restore(conn, scope, token, direction, expected_revision)
        }).map_err(Into::into)
    }

    pub fn capture_excerpt_recorded(
        &self, scope: &StudyHistoryScope, expected_revision: i64, history_group_id: &str,
        excerpt: Excerpt, placement: ExcerptPlacement<'_>,
    ) -> StudyHistoryResult<RecordedExcerptCommit> {
        self.record_excerpt(scope, expected_revision, history_group_id, placement, |_| Ok(excerpt))
    }

    pub fn attach_existing_excerpt_recorded(
        &self, scope: &StudyHistoryScope, expected_revision: i64, history_group_id: &str,
        id: &str, expected_updated_at: f64, placement: ExcerptPlacement<'_>,
    ) -> StudyHistoryResult<RecordedExcerptCommit> {
        self.record_excerpt(scope, expected_revision, history_group_id, placement, |conn| {
            excerpt_capture::load_for_attachment(conn, id, expected_updated_at)
        })
    }

    pub fn update_excerpt_recorded(
        &self,
        scope: &StudyHistoryScope,
        expected_revision: i64,
        history_group_id: &str,
        excerpt: &Excerpt,
        expected: Option<&Excerpt>,
    ) -> StudyHistoryResult<RecordedExcerptCommit> {
        self.with_transaction(|conn| {
            let study = store::study(conn, scope)?;
            let (revision, mut book) = current_workbook(conn, &study, Some(expected_revision))?;
            anyhow::ensure!(!history_group_id.trim().is_empty(), StudyHistoryError::InvalidEdit {
                message: "缺少图编辑历史分组".into(),
            });
            anyhow::ensure!(excerpt.study_set_id == study, StudyHistoryError::ScopeMismatch);
            conn.execute_batch("SAVEPOINT excerpt_edit_guard")?;
            let group = json!(["workbook", history_group_id]).to_string();
            let mut saved_excerpt = None;
            let receipt = record(conn, scope, &study, &group, None, || {
                let saved = excerpt_ops::edit_with_book(
                    conn,
                    excerpt,
                    expected,
                    Some(excerpt.updated_at),
                    Some(&mut book),
                )?;
                saved_excerpt = Some(saved);
                write_recorded_workbook(conn, &study, &book, revision)
            })?;
            conn.execute_batch("RELEASE SAVEPOINT excerpt_edit_guard")?;
            let saved = saved_excerpt.context("摘录编辑未生成记录")?;
            Ok(RecordedExcerptCommit {
                linked_topic_id: saved.linked_node_id.clone(),
                excerpt: saved,
                commit: Some(receipt),
            })
        })
        .map_err(Into::into)
    }

    pub fn merge_excerpt_into_topic_recorded(
        &self,
        scope: &StudyHistoryScope,
        expected_revision: i64,
        history_group_id: &str,
        excerpt_id: &str,
        expected_updated_at: f64,
        target_topic_id: &str,
    ) -> StudyHistoryResult<RecordedExcerptCommit> {
        self.with_transaction(|conn| {
            let study = store::study(conn, scope)?;
            let (revision, mut book) = current_workbook(conn, &study, Some(expected_revision))?;
            anyhow::ensure!(!history_group_id.trim().is_empty(), StudyHistoryError::InvalidEdit {
                message: "缺少图编辑历史分组".into(),
            });
            let owner: Option<String> = conn
                .query_row(
                    "SELECT study_set_id FROM excerpts WHERE id=?1",
                    [excerpt_id],
                    |row| row.get(0),
                )
                .optional()?;
            if let Some(owner) = owner {
                anyhow::ensure!(owner == study, StudyHistoryError::ScopeMismatch);
            }
            conn.execute_batch("SAVEPOINT excerpt_merge_guard")?;
            let group = json!(["workbook", history_group_id]).to_string();
            let mut outcome = None;
            let receipt = record(conn, scope, &study, &group, None, || {
                let (saved, target_id, next_rev) = excerpt_merge::merge_in_tx(
                    conn,
                    &mut book,
                    excerpt_merge::MergeTxRequest {
                        study_id: &study,
                        excerpt_id,
                        expected_updated_at,
                        target_topic_id,
                        current_revision: revision,
                        first_snapshot: None,
                        recorded: true,
                    },
                )?;
                outcome = Some((saved, target_id));
                Ok(next_rev)
            })?;
            conn.execute_batch("RELEASE SAVEPOINT excerpt_merge_guard")?;
            let (saved, target_id) = outcome.context("摘录合并未生成记录")?;
            Ok(RecordedExcerptCommit {
                linked_topic_id: saved.linked_node_id.clone().or(Some(target_id)),
                excerpt: saved,
                commit: Some(receipt),
            })
        })
        .map_err(Into::into)
    }

    fn record_excerpt(
        &self, scope: &StudyHistoryScope, expected_revision: i64, history_group_id: &str,
        placement: ExcerptPlacement<'_>, load: impl FnOnce(&Connection) -> Result<Excerpt>,
    ) -> StudyHistoryResult<RecordedExcerptCommit> {
        self.with_transaction(|conn| {
            let study = store::study(conn, scope)?;
            let (revision, mut book) = current_workbook(conn, &study, Some(expected_revision))?;
            anyhow::ensure!(!history_group_id.trim().is_empty(), StudyHistoryError::InvalidEdit {
                message: "缺少图编辑历史分组".into(),
            });
            let mut excerpt = load(conn)?;
            anyhow::ensure!(excerpt.study_set_id == study, StudyHistoryError::ScopeMismatch);
            let commit = if excerpt.linked_node_id.is_some() {
                // A repeated attachment must leave the undo and redo stacks untouched.
                None
            } else {
                conn.execute_batch("SAVEPOINT excerpt_guard")?;
                let group = json!(["workbook", history_group_id]).to_string();
                let receipt = record(conn, scope, &study, &group, None, || {
                    excerpt_capture::capture_in_tx(
                        conn, &mut excerpt, placement, excerpt_capture::Map::Recorded(&mut book),
                    )?;
                    write_recorded_workbook(conn, &study, &book, revision)
                })?;
                conn.execute_batch("RELEASE SAVEPOINT excerpt_guard")?;
                Some(receipt)
            };
            Ok(RecordedExcerptCommit {
                linked_topic_id: excerpt.linked_node_id.clone(), excerpt, commit,
            })
        }).map_err(Into::into)
    }

    /// Atomically append a dictionary/comment block to a study card, sync its primary linked excerpt
    /// and linked flashcards' backContent, AND publish a real undo/redo entry in `graph_history`.
    #[allow(clippy::too_many_arguments)]
    pub fn append_study_topic_comment_recorded(
        &self,
        scope: &StudyHistoryScope,
        expected_revision: i64,
        topic_id: &str,
        kind: crate::models::CommentBlockKind,
        content: &str,
        history_group_id: &str,
        source_card_id: Option<&str>,
    ) -> StudyHistoryResult<RecordedTopicCommentCommit> {
        self.with_transaction(|conn| {
            conn.execute_batch("SAVEPOINT topic_comment_guard")?;
            let study_id = store::study(conn, scope)?;
            let (revision, mut current) = current_workbook(conn, &study_id, Some(expected_revision))?;
            let study_row = super::read_study(conn, &study_id)?
                .filter(|s| !s.is_trashed)
                .ok_or_else(|| StudyHistoryError::InvalidEdit {
                    message: "学习集不存在或已在废纸篓中".into(),
                })?;
            let group_key = json!(["workbook", history_group_id]).to_string();
            let cli_context = history::capture::pause_cli(conn)?;
            capture::begin(conn, &study_id, EntryKind::Graph)?;
            let outcome = super::excerpt_comments::apply_study_topic_comment_in_tx(
                conn,
                &study_row,
                &mut current,
                topic_id,
                kind,
                content,
                source_card_id,
            )?;
            if outcome.status == "duplicate" {
                let changes = capture::finish(conn, &study_id)?;
                anyhow::ensure!(changes.is_empty(), "duplicate comment check must not mutate database");
                conn.execute_batch(
                    "ROLLBACK TO SAVEPOINT topic_comment_guard; RELEASE SAVEPOINT topic_comment_guard",
                )?;
                return Ok(RecordedTopicCommentCommit {
                    status: outcome.status,
                    commit: None,
                });
            }
            let next_rev = write_recorded_workbook(conn, &study_id, &current, revision)?;
            let changes = capture::finish(conn, &study_id)?;
            let mut receipt = canonical_receipt(conn, &study_id, next_rev, None)?;
            receipt.history = store::publish(conn, scope, &group_key, &changes, None)?;
            history::capture::resume_cli(conn, cli_context)?;
            conn.execute_batch("RELEASE SAVEPOINT topic_comment_guard")?;
            Ok(RecordedTopicCommentCommit {
                status: outcome.status,
                commit: Some(receipt),
            })
        })
        .map_err(Into::into)
    }
}

#[derive(Clone, Debug, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct RecordedTopicCommentCommit {
    pub status: String,
    pub commit: Option<RecordedWorkbookCommit>,
}

#[derive(Debug, serde::Serialize)]
#[serde(rename_all = "camelCase")]
pub struct RecordedExcerptCommit {
    pub excerpt: Excerpt,
    pub linked_topic_id: Option<String>,
    pub commit: Option<RecordedWorkbookCommit>,
}
