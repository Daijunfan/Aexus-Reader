use super::db_work;
use crate::AppState;
use aexus_core::db::{
    HistoryDirection, RecordedExcerptCommit, RecordedTopicCommentCommit, RecordedWorkbookCommit,
    StudyHistoryEdit, StudyHistoryError, StudyHistoryResult, StudyHistoryScope, StudyHistoryToken,
};
use aexus_core::excerpt::{CreateExcerptInput, ExcerptPlacement};
use aexus_core::models::{CommentBlockKind, ExcerptInsertionMode};
use aexus_core::AexusDatabase;
use serde::Serialize;
use tauri::State;

#[derive(Serialize)]
#[serde(untagged)]
enum Failure {
    Domain(StudyHistoryError),
    Host { code: &'static str },
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct HistoryCommandError {
    #[serde(flatten)]
    detail: Failure,
    display_message: String,
}

type HistoryCommandResult<T> = Result<T, HistoryCommandError>;

// Keep the domain result intact across the blocking boundary. A failed task
// carries no evidence about whether the underlying transaction committed.
async fn history_work<T: Send + 'static>(
    state: State<'_, AppState>,
    work: impl FnOnce(&AexusDatabase) -> StudyHistoryResult<T> + Send + 'static,
) -> HistoryCommandResult<T> {
    db_work(state, move |db| Ok(work(db)))
        .await
        .map_err(|display_message| HistoryCommandError {
            detail: Failure::Host { code: "executionFailed" },
            display_message,
        })?
        .map_err(|error| HistoryCommandError {
            display_message: error.to_string(),
            detail: Failure::Domain(error),
        })
}

#[tauri::command]
pub async fn open_study_history(
    state: State<'_, AppState>,
    study_set_id: String,
) -> HistoryCommandResult<StudyHistoryScope> {
    history_work(state, move |db| db.open_study_history(&study_set_id)).await
}

#[tauri::command]
pub async fn close_study_history(
    state: State<'_, AppState>,
    scope: StudyHistoryScope,
) -> HistoryCommandResult<()> {
    history_work(state, move |db| db.close_study_history(&scope)).await
}

#[tauri::command]
pub async fn save_study_workbook_recorded(
    state: State<'_, AppState>,
    scope: StudyHistoryScope,
    edit: StudyHistoryEdit,
    expected_revision: i64,
    coalesce_with: Option<StudyHistoryToken>,
) -> HistoryCommandResult<RecordedWorkbookCommit> {
    history_work(state, move |db| {
        db.save_study_workbook_recorded(&scope, &edit, expected_revision, coalesce_with.as_ref())
    })
    .await
}

#[tauri::command]
pub async fn restore_study_history(
    state: State<'_, AppState>,
    scope: StudyHistoryScope,
    token: StudyHistoryToken,
    direction: HistoryDirection,
    expected_revision: i64,
) -> HistoryCommandResult<RecordedWorkbookCommit> {
    history_work(state, move |db| {
        db.restore_study_history(&scope, &token, direction, expected_revision)
    })
    .await
}

#[tauri::command]
pub async fn append_study_topic_comment_recorded(
    state: State<'_, AppState>,
    scope: StudyHistoryScope,
    expected_revision: i64,
    topic_id: String,
    content: String,
    history_group_id: String,
    source_card_id: Option<String>,
) -> HistoryCommandResult<RecordedTopicCommentCommit> {
    history_work(state, move |db| {
        db.append_study_topic_comment_recorded(
            &scope,
            expected_revision,
            &topic_id,
            CommentBlockKind::PlainText,
            &content,
            &history_group_id,
            source_card_id.as_deref(),
        )
    })
    .await
}

#[tauri::command]
pub async fn create_excerpt_recorded(
    state: State<'_, AppState>,
    scope: StudyHistoryScope,
    expected_revision: i64,
    history_group_id: String,
    input: CreateExcerptInput,
) -> HistoryCommandResult<RecordedExcerptCommit> {
    history_work(state, move |db| {
        aexus_core::excerpt::create_excerpt_recorded(
            db, &scope, expected_revision, &history_group_id, input,
        )
    })
    .await
}

#[tauri::command]
#[allow(clippy::too_many_arguments)]
pub async fn attach_excerpt_to_map_recorded(
    state: State<'_, AppState>,
    scope: StudyHistoryScope,
    expected_revision: i64,
    history_group_id: String,
    id: String,
    expected_updated_at: f64,
    sheet_index: usize,
    parent_topic_id: Option<String>,
    target_topic_id: Option<String>,
    insertion_mode: Option<ExcerptInsertionMode>,
) -> HistoryCommandResult<RecordedExcerptCommit> {
    history_work(state, move |db| {
        db.attach_existing_excerpt_recorded(
            &scope, expected_revision, &history_group_id, &id, expected_updated_at,
            ExcerptPlacement {
                sheet_index,
                target_id: target_topic_id.as_deref().or(parent_topic_id.as_deref()),
                mode: insertion_mode,
            },
        )
    })
    .await
}

#[test]
fn excerpt_ipc_resolves_both_target_names_and_keeps_sequential_peers() {
    use aexus_core::models::{AexusDocument, DocumentFormat, Excerpt, StudySet};
    use serde_json::{json, Value};
    use std::sync::Arc;
    use tauri::{ipc, test, webview::InvokeRequest};

    let db = Arc::new(AexusDatabase::open_in_memory().unwrap());
    let doc = AexusDocument::new("source", "source.pdf", DocumentFormat::Pdf, 1, 0);
    db.upsert_document(&doc).unwrap();
    let study = StudySet::new("study", vec![doc.id.clone()]);
    db.upsert_study_set(&study).unwrap();
    let (mut revision, _) = db.load_or_create_workbook(&study.id).unwrap();
    let scope = db.open_study_history(&study.id).unwrap();
    let app = crate::register_commands(test::mock_builder())
        .manage(AppState { db: db.clone() })
        .build(test::mock_context(test::noop_assets())).unwrap();
    let mock = tauri::WebviewWindowBuilder::new(&app, "test", Default::default())
        .visible(false).focused(false).build().unwrap();
    let invoke = |cmd: &str, body| {
        test::get_ipc_response(&mock, InvokeRequest {
            cmd: cmd.into(), callback: ipc::CallbackFn(0), error: ipc::CallbackFn(1),
            url: if cfg!(windows) { "http://tauri.localhost" } else { "tauri://localhost" }.parse().unwrap(),
            body: ipc::InvokeBody::Json(body), headers: Default::default(),
            invoke_key: test::INVOKE_KEY.into(),
        }).unwrap().deserialize::<Value>().unwrap()
    };

    let key = "excerpt.default-insertion-mode";
    let get_mode = || invoke("get_setting", json!({"key": key}));
    let get_anchor = || invoke("get_excerpt_anchor", json!({"studySetId": study.id}));
    let set_anchor = |id: &Value| {
        invoke("set_excerpt_anchor", json!({"studySetId": study.id, "topicId": id}))
    };
    assert_eq!(get_mode(), "sibling");
    assert_eq!(get_anchor(), Value::Null);
    let mut capture = |text: String| {
        let result = invoke("create_excerpt_recorded", json!({
            "scope": scope, "expectedRevision": revision, "historyGroupId": text,
            "input": { "studySetId": study.id, "documentId": doc.id, "pageIndex": 0,
                "text": text, "rects": [], "colorIndex": 0,
                "targetTopicId": get_anchor(), "insertionMode": get_mode() }
        }));
        revision += 1;
        assert_eq!(result["commit"]["revision"], revision);
        assert!(result["linkedTopicId"].is_string());
        result["linkedTopicId"].clone()
    };
    for index in 0..7 {
        let peer = capture(format!("peer-{index}"));
        set_anchor(&peer);
        assert_eq!(get_anchor(), peer);
    }
    let target = get_anchor();
    assert_eq!(invoke("set_setting", json!({"key": key, "value": "Child"})), "child");
    for index in 0..2 {
        capture(format!("child-{index}"));
        assert_eq!(get_anchor(), target);
    }
    let source = |text| db.capture_excerpt(
        Excerpt::new(&study.id, &doc.id, 0, text, 0), Some(false), 0, None,
    ).unwrap();
    let peer = source("attached");
    let result = invoke("attach_excerpt_to_map_recorded", json!({
        "scope": scope, "expectedRevision": revision, "historyGroupId": "attach",
        "id": peer.id, "expectedUpdatedAt": peer.updated_at, "sheetIndex": 0,
        "targetTopicId": target, "insertionMode": "sibling"
    }));
    assert!(result["commit"]["history"]["token"].is_string());
    let child = source("legacy");
    invoke("attach_excerpt_to_map", json!({
        "id": child.id, "expectedUpdatedAt": child.updated_at, "sheetIndex": 0, "parentTopicId": target
    }));
    let (_, book) = db.load_or_create_workbook(&study.id).unwrap();
    let peers = &book.sheets[0].root.children;
    assert_eq!(peers.len(), 8);
    assert_eq!(peers[7].title, "attached");
    let children = &peers[6].children;
    assert_eq!(children.iter().map(|n| n.title.as_str()).collect::<Vec<_>>(), ["child-0", "child-1", "legacy"]);
    set_anchor(&Value::Null);
    assert_eq!(get_anchor(), Value::Null);
}
