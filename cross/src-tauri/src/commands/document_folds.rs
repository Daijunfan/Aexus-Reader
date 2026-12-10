use super::db_work;
use crate::AppState;
use aexus_core::document_folds::{self, FoldConflict, FoldEditGuard, FoldSnapshot};
use aexus_core::models::{AexusDocument, PdfReadingFold};
use aexus_core::AexusDatabase;
use serde::Serialize;
use tauri::State;

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
enum FoldEditErrorKind {
    Conflict,
    OperationFailed,
}

#[derive(Serialize)]
pub struct FoldEditError {
    kind: FoldEditErrorKind,
    message: String,
}

impl FoldEditError {
    fn operation_failed(message: String) -> Self {
        Self { kind: FoldEditErrorKind::OperationFailed, message }
    }

    fn domain(error: anyhow::Error) -> Self {
        let kind = if error.downcast_ref::<FoldConflict>().is_some() {
            FoldEditErrorKind::Conflict
        } else {
            FoldEditErrorKind::OperationFailed
        };
        Self { kind, message: error.to_string() }
    }
}

type FoldResult<T> = Result<T, FoldEditError>;

async fn fold_work<T: Send + 'static>(
    state: State<'_, AppState>,
    work: impl FnOnce(&AexusDatabase) -> anyhow::Result<T> + Send + 'static,
) -> FoldResult<T> {
    db_work(state, move |db| Ok(work(db)))
        .await
        .map_err(FoldEditError::operation_failed)?
        .map_err(FoldEditError::domain)
}

#[tauri::command]
pub async fn get_fold_edit_snapshot(
    state: State<'_, AppState>,
    document_id: String,
    fold_id: String,
) -> FoldResult<FoldSnapshot> {
    fold_work(state, move |db| {
        document_folds::capture_fold_snapshot(db, &document_id, &fold_id)
    })
    .await
}

#[tauri::command]
pub async fn upsert_document_fold(
    state: State<'_, AppState>,
    expected: FoldEditGuard,
    fold: PdfReadingFold,
) -> FoldResult<AexusDocument> {
    fold_work(state, move |db| document_folds::upsert_fold(db, &expected, fold)).await
}

#[tauri::command]
pub async fn remove_document_fold(
    state: State<'_, AppState>,
    expected: FoldEditGuard,
) -> FoldResult<AexusDocument> {
    fold_work(state, move |db| document_folds::remove_fold(db, &expected)).await
}
