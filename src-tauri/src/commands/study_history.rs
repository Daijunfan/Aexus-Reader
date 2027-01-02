use super::db_work;
use crate::AppState;
use aexus_core::db::{
    HistoryDirection, RecordedExcerptCommit, RecordedTopicCommentCommit, RecordedWorkbookCommit,
    StudyHistoryEdit, StudyHistoryError, StudyHistoryResult, StudyHistoryScope, StudyHistoryToken,
};
use aexus_core::excerpt::{CreateExcerptInput, ExcerptPlacement};
use aexus_core::models::{CommentBlockKind, Excerpt, ExcerptInsertionMode};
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

#[derive(serde::Deserialize)]
#[serde(rename_all = "camelCase")]
struct AttachExcerptRecordedPayload {
    scope: StudyHistoryScope,
    expected_revision: i64,
    history_group_id: String,
    id: String,
    expected_updated_at: f64,
    sheet_index: usize,
    parent_topic_id: Option<String>,
    target_topic_id: Option<String>,
    insertion_mode: Option<ExcerptInsertionMode>,
}

#[tauri::command]
pub async fn attach_excerpt_to_map_recorded(
    state: State<'_, AppState>,
    request: tauri::ipc::Request<'_>,
) -> HistoryCommandResult<RecordedExcerptCommit> {
    let payload: AttachExcerptRecordedPayload = match request.body() {
        tauri::ipc::InvokeBody::Json(value) => serde_json::from_value(value.clone())
            .map_err(|error| HistoryCommandError {
                detail: Failure::Host { code: "invalidArgs" },
                display_message: error.to_string(),
            })?,
        tauri::ipc::InvokeBody::Raw(_) => {
            return Err(HistoryCommandError {
                detail: Failure::Host { code: "invalidArgs" },
                display_message: "Expected JSON payload".into(),
            });
        }
    };
    history_work(state, move |db| {
        db.attach_existing_excerpt_recorded(
            &payload.scope,
            payload.expected_revision,
            &payload.history_group_id,
            &payload.id,
            payload.expected_updated_at,
            ExcerptPlacement {
                sheet_index: payload.sheet_index,
                target_id: payload
                    .target_topic_id
                    .as_deref()
                    .or(payload.parent_topic_id.as_deref()),
                mode: payload.insertion_mode,
            },
        )
    })
    .await
}

#[tauri::command]
pub async fn update_excerpt_recorded(
    state: State<'_, AppState>,
    scope: StudyHistoryScope,
    expected_revision: i64,
    history_group_id: String,
    excerpt: Excerpt,
    expected: Option<Excerpt>,
) -> HistoryCommandResult<RecordedExcerptCommit> {
    history_work(state, move |db| {
        db.update_excerpt_recorded(
            &scope,
            expected_revision,
            &history_group_id,
            &excerpt,
            expected.as_ref(),
        )
    })
    .await
}

#[tauri::command]
pub async fn merge_excerpt_into_topic_recorded(
    state: State<'_, AppState>,
    scope: StudyHistoryScope,
    expected_revision: i64,
    history_group_id: String,
    excerpt_id: String,
    expected_updated_at: f64,
    target_topic_id: String,
) -> HistoryCommandResult<RecordedExcerptCommit> {
    history_work(state, move |db| {
        db.merge_excerpt_into_topic_recorded(
            &scope,
            expected_revision,
            &history_group_id,
            &excerpt_id,
            expected_updated_at,
            &target_topic_id,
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

#[test]
fn recorded_excerpt_edit_and_merge_preserve_mindmap_undo_redo_stack() {
    use aexus_core::models::{AexusDocument, DocumentFormat, StudySet};
    use serde_json::{json, Value};
    use std::sync::Arc;
    use tauri::{ipc, test, webview::InvokeRequest};

    let db = Arc::new(AexusDatabase::open_in_memory().unwrap());
    let doc = AexusDocument::new("source", "source.pdf", DocumentFormat::Pdf, 2, 0);
    db.upsert_document(&doc).unwrap();
    let study = StudySet::new("study", vec![doc.id.clone()]);
    db.upsert_study_set(&study).unwrap();
    let (mut revision, _) = db.load_or_create_workbook(&study.id).unwrap();
    let scope = db.open_study_history(&study.id).unwrap();
    let app = crate::register_commands(test::mock_builder())
        .manage(AppState { db: db.clone() })
        .build(test::mock_context(test::noop_assets()))
        .unwrap();
    let mock = tauri::WebviewWindowBuilder::new(&app, "test-rec", Default::default())
        .visible(false)
        .focused(false)
        .build()
        .unwrap();
    let invoke = |cmd: &str, body| {
        test::get_ipc_response(
            &mock,
            InvokeRequest {
                cmd: cmd.into(),
                callback: ipc::CallbackFn(0),
                error: ipc::CallbackFn(1),
                url: if cfg!(windows) {
                    "http://tauri.localhost"
                } else {
                    "tauri://localhost"
                }
                .parse()
                .unwrap(),
                body: ipc::InvokeBody::Json(body),
                headers: Default::default(),
                invoke_key: test::INVOKE_KEY.into(),
            },
        )
        .unwrap()
        .deserialize::<Value>()
        .unwrap()
    };

    // Step 1: Capture two excerpts into MindMap (revisions +1, +2)
    let first = invoke(
        "create_excerpt_recorded",
        json!({
            "scope": scope, "expectedRevision": revision, "historyGroupId": "cap-1",
            "input": { "studySetId": study.id, "documentId": doc.id, "pageIndex": 0,
                "text": "Alpha note", "rects": [], "colorIndex": 0 }
        }),
    );
    revision += 1;
    let first_topic = first["linkedTopicId"].as_str().unwrap().to_owned();
    let second = invoke(
        "create_excerpt_recorded",
        json!({
            "scope": scope, "expectedRevision": revision, "historyGroupId": "cap-2",
            "input": { "studySetId": study.id, "documentId": doc.id, "pageIndex": 0,
                "text": "Beta note", "rects": [], "colorIndex": 1 }
        }),
    );
    revision += 1;
    let mut second_excerpt: Excerpt = serde_json::from_value(second["excerpt"].clone()).unwrap();

    // Step 2: Recorded edit (recolor + text change)
    second_excerpt.color_index = 4;
    second_excerpt.text = "Beta edited".into();
    let edited = invoke(
        "update_excerpt_recorded",
        json!({
            "scope": scope, "expectedRevision": revision, "historyGroupId": "edit-2",
            "excerpt": second_excerpt
        }),
    );
    revision += 1;
    assert_eq!(edited["commit"]["revision"], revision);
    let edit_token = edited["commit"]["history"]["token"].clone();
    let edited_excerpt: Excerpt = serde_json::from_value(edited["excerpt"].clone()).unwrap();
    assert_eq!(edited_excerpt.color_index, 4);
    assert_eq!(edited_excerpt.text, "Beta edited");

    // Step 3: Recorded merge into first topic
    let merged = invoke(
        "merge_excerpt_into_topic_recorded",
        json!({
            "scope": scope, "expectedRevision": revision, "historyGroupId": "merge-2",
            "excerptId": edited_excerpt.id, "expectedUpdatedAt": edited_excerpt.updated_at,
            "targetTopicId": first_topic
        }),
    );
    revision += 1;
    assert_eq!(merged["commit"]["revision"], revision);
    let merge_token = merged["commit"]["history"]["token"].clone();
    assert_eq!(merged["linkedTopicId"].as_str(), Some(first_topic.as_str()));

    // Step 4: Undo merge -> excerpt reverts to its own linked topic
    let undo_merge = invoke(
        "restore_study_history",
        json!({
            "scope": scope, "token": merge_token, "direction": "undo", "expectedRevision": revision
        }),
    );
    revision += 1;
    assert_eq!(undo_merge["revision"], revision);
    let after_undo_merge = db.get_excerpt(&edited_excerpt.id).unwrap().unwrap();
    assert_eq!(after_undo_merge.linked_node_id, edited_excerpt.linked_node_id);
    assert_eq!(after_undo_merge.text, "Beta edited");

    // Step 5: Undo edit -> excerpt reverts to original color=1 and text="Beta note"
    let undo_edit = invoke(
        "restore_study_history",
        json!({
            "scope": scope, "token": edit_token, "direction": "undo", "expectedRevision": revision
        }),
    );
    revision += 1;
    assert_eq!(undo_edit["revision"], revision);
    let after_undo_edit = db.get_excerpt(&edited_excerpt.id).unwrap().unwrap();
    assert_eq!(after_undo_edit.color_index, 1);
    assert_eq!(after_undo_edit.text, "Beta note");

    // Step 6: Redo edit -> color=4 and text="Beta edited" restored cleanly
    let redo_edit = invoke(
        "restore_study_history",
        json!({
            "scope": scope, "token": undo_edit["history"]["token"], "direction": "redo", "expectedRevision": revision
        }),
    );
    revision += 1;
    assert_eq!(redo_edit["revision"], revision);
    let after_redo_edit = db.get_excerpt(&edited_excerpt.id).unwrap().unwrap();
    assert_eq!(after_redo_edit.color_index, 4);
    assert_eq!(after_redo_edit.text, "Beta edited");
}

#[test]
fn batch_tags_before_and_after_recorded_excerpt_recolor_never_hit_row_conflict() {
    use aexus_core::models::{AexusDocument, DocumentFormat, StudySet};
    use aexus_mind::{Sheet, Topic, Workbook};
    use serde_json::{json, Value};
    use std::sync::Arc;
    use tauri::{ipc, test, webview::InvokeRequest};

    let db = Arc::new(AexusDatabase::open_in_memory().unwrap());
    let doc = AexusDocument::new("toc-doc", "toc.pdf", DocumentFormat::Pdf, 5, 0);
    db.upsert_document(&doc).unwrap();
    let study = StudySet::new("toc-study", vec![doc.id.clone()]);
    let mut root = Topic::new("Book Root");
    let ch1 = Topic::new("Chapter 1");
    let ch2 = Topic::new("Chapter 2");
    let ch1_id = ch1.id.clone();
    let ch2_id = ch2.id.clone();
    root.children.extend([ch1, ch2]);
    let wb = Workbook::single_sheet(Sheet::new("Main", root));
    db.create_study_with_workbook(&study, &wb).unwrap();
    let (mut revision, _) = db.get_study_workbook(&study.id).unwrap().unwrap();
    let scope = db.open_study_history(&study.id).unwrap();

    let app = crate::register_commands(test::mock_builder())
        .manage(AppState { db: db.clone() })
        .build(test::mock_context(test::noop_assets()))
        .unwrap();
    let mock = tauri::WebviewWindowBuilder::new(&app, "test-batch-tag", Default::default())
        .visible(false)
        .focused(false)
        .build()
        .unwrap();
    let invoke = |cmd: &str, body| {
        test::get_ipc_response(
            &mock,
            InvokeRequest {
                cmd: cmd.into(),
                callback: ipc::CallbackFn(0),
                error: ipc::CallbackFn(1),
                url: if cfg!(windows) {
                    "http://tauri.localhost"
                } else {
                    "tauri://localhost"
                }
                .parse()
                .unwrap(),
                body: ipc::InvokeBody::Json(body),
                headers: Default::default(),
                invoke_key: test::INVOKE_KEY.into(),
            },
        )
        .unwrap()
        .deserialize::<Value>()
        .unwrap()
    };

    // Capture a linked excerpt as child of plain TOC topic Chapter 1.
    let captured = invoke(
        "create_excerpt_recorded",
        json!({
            "scope": scope, "expectedRevision": revision, "historyGroupId": "cap-ch1",
            "input": { "studySetId": study.id, "documentId": doc.id, "pageIndex": 1,
                "text": "Linked quote under Chapter 1", "rects": [], "colorIndex": 0,
                "targetTopicId": ch1_id, "insertionMode": "child" }
        }),
    );
    revision += 1;
    let mut book: Workbook = serde_json::from_value(captured["commit"]["workbook"].clone()).unwrap();
    let mut excerpt: Excerpt = serde_json::from_value(captured["excerpt"].clone()).unwrap();
    let excerpt_topic_id = captured["linkedTopicId"].as_str().unwrap().to_owned();

    let batch_add_tag = |tag: &str, rev: &mut i64, current: &mut Workbook| -> Value {
        let source = current.clone();
        let mut next = current.clone();
        for tid in [&ch1_id, &ch2_id, &excerpt_topic_id] {
            if let Some(topic) = next.sheets[0].find_mut(tid) {
                if !topic.labels.iter().any(|l| l == tag) {
                    topic.labels.push(tag.to_owned());
                }
            }
        }
        let saved = invoke(
            "save_study_workbook_recorded",
            json!({
                "scope": scope,
                "expectedRevision": *rev,
                "edit": {
                    "kind": "workbook",
                    "source": source,
                    "workbook": next,
                    "historyGroupId": format!("tag-{tag}")
                }
            }),
        );
        *rev += 1;
        assert_eq!(saved["revision"], *rev);
        *current = serde_json::from_value(saved["workbook"].clone()).unwrap();
        saved["history"]["token"].clone()
    };

    // Batch tags sea, wave, fog before recolor.
    for tag in ["sea", "wave", "fog"] {
        batch_add_tag(tag, &mut revision, &mut book);
    }

    // Recolor linked excerpt via recorded command (materializes ancestor path into mindmap_nodes).
    excerpt.color_index = 3;
    let recolored = invoke(
        "update_excerpt_recorded",
        json!({
            "scope": scope,
            "expectedRevision": revision,
            "historyGroupId": "recolor-ch1-ex",
            "excerpt": excerpt
        }),
    );
    revision += 1;
    assert_eq!(recolored["commit"]["revision"], revision);
    book = serde_json::from_value(recolored["commit"]["workbook"].clone()).unwrap();

    // Subsequent batch tags hill and rain MUST NOT hit StudyHistoryError::RowConflict!
    let hill_token = batch_add_tag("hill", &mut revision, &mut book);
    let rain_token = batch_add_tag("rain", &mut revision, &mut book);
    assert_eq!(
        book.sheets[0].find(&ch1_id).unwrap().labels,
        vec!["sea", "wave", "fog", "hill", "rain"]
    );

    // Undo rain -> Undo hill -> exact persistence preserved cleanly.
    let undo_rain = invoke(
        "restore_study_history",
        json!({
            "scope": scope, "token": rain_token, "direction": "undo", "expectedRevision": revision
        }),
    );
    revision += 1;
    assert_eq!(undo_rain["revision"], revision);
    let after_undo_rain: Workbook = serde_json::from_value(undo_rain["workbook"].clone()).unwrap();
    assert_eq!(
        after_undo_rain.sheets[0].find(&ch1_id).unwrap().labels,
        vec!["sea", "wave", "fog", "hill"]
    );

    let undo_hill = invoke(
        "restore_study_history",
        json!({
            "scope": scope, "token": hill_token, "direction": "undo", "expectedRevision": revision
        }),
    );
    revision += 1;
    assert_eq!(undo_hill["revision"], revision);
    let after_undo_hill: Workbook = serde_json::from_value(undo_hill["workbook"].clone()).unwrap();
    assert_eq!(
        after_undo_hill.sheets[0].find(&ch1_id).unwrap().labels,
        vec!["sea", "wave", "fog"]
    );
}
