use super::{db_work, map_err, AppState, CmdResult};
use crate::ai_agent::AiAgentManager;
use crate::commands::reader_ocr::OcrJobRegistry;
use crate::fold_export::FoldExportJobs;
use crate::presentation::{trusted_main, HostWindowMode};
use aexus_core::backup::{
    self, ActiveRestoreMode, ActiveRestorePreview, ActiveRestoreReport, BackupRun,
};
use std::{
    path::{Path, PathBuf},
    sync::{Arc, Mutex},
};
use tauri::{Manager, Runtime, State, WebviewWindow};

struct RestoreBarrier {
    ocr_jobs: Arc<OcrJobRegistry>,
    ai_manager: Arc<AiAgentManager>,
    fold_jobs: FoldExportJobs,
}

impl RestoreBarrier {
    fn enter(
        ocr_jobs: &Arc<OcrJobRegistry>,
        ai_manager: &Arc<AiAgentManager>,
        fold_jobs: &FoldExportJobs,
    ) -> Self {
        ocr_jobs.begin_restore_block();
        ai_manager.begin_restore_block();
        fold_jobs.begin_restore_block();
        Self {
            ocr_jobs: Arc::clone(ocr_jobs),
            ai_manager: Arc::clone(ai_manager),
            fold_jobs: fold_jobs.clone(),
        }
    }
}

impl Drop for RestoreBarrier {
    fn drop(&mut self) {
        self.fold_jobs.end_restore_block();
        self.ai_manager.end_restore_block();
        self.ocr_jobs.end_restore_block();
    }
}

fn check_quiesce_outcome(
    barrier: RestoreBarrier,
    ocr_drained: bool,
    ai_drained: bool,
    fold_drained: bool,
) -> CmdResult<RestoreBarrier> {
    let mut stuck = Vec::new();
    if !ocr_drained {
        stuck.push("OCR 识别");
    }
    if !ai_drained {
        stuck.push("AI 助手");
    }
    if !fold_drained {
        stuck.push("折叠导出");
    }
    if !stuck.is_empty() {
        return Err(format!(
            "以下后台任务未能在超时内停止（{}），已中止替换文库以保护数据安全，请稍后重试",
            stuck.join("、")
        ));
    }
    Ok(barrier)
}

async fn quiesce_for_replace_restore(
    ocr_jobs: &Arc<OcrJobRegistry>,
    ai_manager: &Arc<AiAgentManager>,
    fold_jobs: &FoldExportJobs,
) -> CmdResult<RestoreBarrier> {
    let barrier = RestoreBarrier::enter(ocr_jobs, ai_manager, fold_jobs);
    let (ocr_drained, ai_drained, fold_drained) = tokio::join!(
        ocr_jobs.cancel_all(),
        ai_manager.cancel_all_for_restore(),
        fold_jobs.cancel_active(),
    );
    check_quiesce_outcome(barrier, ocr_drained, ai_drained, fold_drained)
}

#[cfg(test)]
async fn quiesce_for_replace_restore_with_timeout(
    ocr_jobs: &Arc<OcrJobRegistry>,
    ai_manager: &Arc<AiAgentManager>,
    fold_jobs: &FoldExportJobs,
    timeout: std::time::Duration,
) -> CmdResult<RestoreBarrier> {
    let barrier = RestoreBarrier::enter(ocr_jobs, ai_manager, fold_jobs);
    let (ocr_drained, ai_drained, fold_drained) = tokio::join!(
        ocr_jobs.cancel_all_with_timeout(timeout),
        ai_manager.cancel_all_for_restore_with_timeout(timeout),
        fold_jobs.cancel_active_with_timeout(timeout),
    );
    check_quiesce_outcome(barrier, ocr_drained, ai_drained, fold_drained)
}

/// The completion panel can open only the library produced by its last restore.
#[derive(Default)]
pub(crate) struct RestoredLibrary(Mutex<Option<PathBuf>>);

impl RestoredLibrary {
    pub(crate) fn remember(&self, database: &Path) {
        *self.0.lock().unwrap_or_else(|e| e.into_inner()) =
            aexus_core::portable_path::canonicalize_portable(database).ok();
    }

    fn check(&self, database: &Path) -> CmdResult<()> {
        let resolved = aexus_core::portable_path::canonicalize_portable(database).map_err(map_err)?;
        if self.0.lock().unwrap_or_else(|e| e.into_inner()).as_ref() != Some(&resolved)
            || !resolved.is_file()
        {
            return Err("恢复目标已改变，请重新检查文库".into());
        }
        Ok(())
    }
}

#[tauri::command]
pub async fn open_restored_library<R: Runtime>(
    window: WebviewWindow<R>,
    mode: State<'_, HostWindowMode>,
    restored: State<'_, RestoredLibrary>,
    database: PathBuf,
) -> CmdResult<()> {
    if !trusted_main(&window)
        || mode.hidden
        || mode.headless
        || mode.mind_workbook_path.is_some()
        || !window.is_visible().map_err(map_err)?
    {
        return Err("请从当前文库窗口打开恢复的文库".into());
    }
    restored.check(&database)?;
    let environment = backup::library_session_environment(&database).map_err(map_err)?;
    let mut child = std::process::Command::new(std::env::current_exe().map_err(map_err)?)
        .envs(environment)
        .env_remove("AEXUS_READER_DEMO")
        .spawn()
        .map_err(map_err)?;
    std::thread::spawn(move || {
        let _ = child.wait();
    });
    Ok(())
}

#[tauri::command]
pub async fn local_backup_schedule<R: Runtime>(
    window: WebviewWindow<R>,
    state: State<'_, AppState>,
    run: bool,
) -> CmdResult<BackupRun> {
    if !trusted_main(&window) {
        return Err("需要本地工作区".into());
    }
    db_work(state, move |db| {
        if run {
            backup::run_due_backup(db, true)
        } else {
            backup::backup_schedule_status(db)
        }
        .map_err(map_err)
    })
    .await
}

#[tauri::command]
pub async fn preview_active_restore<R: Runtime>(
    window: WebviewWindow<R>,
    state: State<'_, AppState>,
    bundle_path: PathBuf,
    action: ActiveRestoreMode,
) -> CmdResult<ActiveRestorePreview> {
    if !trusted_main(&window) {
        return Err("需要本地工作区".into());
    }
    db_work(state, move |db| {
        backup::preview_active_restore(db, &bundle_path, action).map_err(map_err)
    })
    .await
}

#[tauri::command]
pub async fn apply_active_restore<R: Runtime>(
    window: WebviewWindow<R>,
    mode: State<'_, HostWindowMode>,
    state: State<'_, AppState>,
    restored: State<'_, RestoredLibrary>,
    bundle_path: PathBuf,
    preview: ActiveRestorePreview,
) -> CmdResult<ActiveRestoreReport> {
    if !trusted_main(&window)
        || mode.hidden
        || mode.mind_workbook_path.is_some()
        || !window.is_visible().map_err(map_err)?
    {
        return Err("请在当前文库窗口中确认恢复".into());
    }
    let _restore_barrier = if preview.mode == ActiveRestoreMode::Replace {
        let ocr_jobs = Arc::clone(window.state::<Arc<OcrJobRegistry>>().inner());
        let ai_manager = Arc::clone(window.state::<Arc<AiAgentManager>>().inner());
        let fold_jobs = window.state::<FoldExportJobs>().inner().clone();
        Some(quiesce_for_replace_restore(&ocr_jobs, &ai_manager, &fold_jobs).await?)
    } else {
        None
    };
    let report = db_work(state, move |db| {
        backup::apply_active_restore(
            db,
            &bundle_path,
            preview.mode,
            Some(&preview.current_digest),
            Some(&preview.package_digest),
        )
        .map_err(map_err)
    })
    .await?;
    if report.mode == ActiveRestoreMode::Replace {
        restored.remember(&report.previous_database_path);
    }
    Ok(report)
}

#[test]
fn restore_target_belongs_to_the_latest_receipt() {
    let targets = RestoredLibrary::default();
    let first = tempfile::NamedTempFile::new().unwrap();
    let next = tempfile::NamedTempFile::new().unwrap();
    assert!(targets.check(first.path()).is_err());
    targets.remember(first.path());
    assert!(targets.check(first.path()).is_ok());
    targets.remember(next.path());
    assert!(targets.check(first.path()).is_err());
    assert!(targets.check(next.path()).is_ok());
}

#[tokio::test]
async fn replace_restore_barrier_blocks_new_jobs_and_fails_on_timeout_without_wedging() {
    let ocr_jobs = Arc::new(OcrJobRegistry::default());
    let ai_manager = Arc::new(AiAgentManager::default());
    let fold_jobs = FoldExportJobs::default();

    let ocr_active = ocr_jobs.start("doc-restore-1").unwrap();
    let (_ai_cancel_rx, _ai_discard, ai_done_tx) = ai_manager
        .insert_stub_run_for_test("sess-restore-1", "run-1")
        .unwrap();
    let fold_active = fold_jobs.start_stub_job_for_test().unwrap();

    // All three tasks stay alive past timeout -> must return retryable Err and drop barrier.
    let err = match quiesce_for_replace_restore_with_timeout(
        &ocr_jobs,
        &ai_manager,
        &fold_jobs,
        std::time::Duration::from_millis(40),
    )
    .await
    {
        Ok(_) => panic!("stuck background jobs must fail restore quiesce"),
        Err(err) => err,
    };
    assert!(err.contains("OCR 识别"), "error should mention OCR: {err}");
    assert!(err.contains("AI 助手"), "error should mention AI: {err}");
    assert!(err.contains("折叠导出"), "error should mention fold export: {err}");

    // Barrier must have dropped on Err, so unrelated new jobs can start again.
    let probe_ocr = ocr_jobs
        .start("doc-unrelated")
        .expect("barrier must release on timeout error");
    drop(probe_ocr);

    // Once active writers finish, retrying quiesce succeeds and holds the barrier until dropped.
    drop(ocr_active);
    let _ = ai_done_tx.send(true);
    fold_active.finish();

    let barrier = quiesce_for_replace_restore_with_timeout(
        &ocr_jobs,
        &ai_manager,
        &fold_jobs,
        std::time::Duration::from_millis(200),
    )
    .await
    .expect("quiesce must succeed once active tasks exit");

    assert!(ocr_jobs.start("doc-blocked").is_err());
    assert!(ai_manager
        .insert_stub_run_for_test("sess-blocked", "run-2")
        .is_err());
    assert!(fold_jobs.start_stub_job_for_test().is_err());

    drop(barrier);
    let ocr_after = ocr_jobs.start("doc-after").expect("OCR unblocked after drop");
    drop(ocr_after);
    let (_rx, _discard, done) = ai_manager
        .insert_stub_run_for_test("sess-after", "run-3")
        .expect("AI unblocked after drop");
    let _ = done.send(true);
    let fold_after = fold_jobs
        .start_stub_job_for_test()
        .expect("fold export unblocked after drop");
    fold_after.finish();
}
