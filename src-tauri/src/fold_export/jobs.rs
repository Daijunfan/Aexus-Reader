use super::owner::OwnerToken;
use super::types::{FoldExportJob, FoldExportOutcome, FoldJobError, FoldJobErrorKind};
use aexus_core::fold_export::{self, FoldExportCancelResult, FoldExportControl, FoldExportRequest};
use aexus_core::AexusDatabase;
use std::sync::{Arc, Mutex, MutexGuard, Weak};
use std::time::{Duration, Instant};
use tauri::{Runtime, WebviewWindow};
use tokio::sync::watch;
use uuid::Uuid;

const MAX_ACTIVE_JOBS: usize = 4;
const MAX_FINISHED_JOBS: usize = 16;
const FINISHED_TTL: Duration = Duration::from_secs(15 * 60);

struct Completion {
    outcome: FoldExportOutcome,
    finished_at: Instant,
}

pub(super) struct Job {
    id: Uuid,
    owner: Option<OwnerToken>,
    database: Weak<AexusDatabase>,
    control: Arc<FoldExportControl>,
    completion: watch::Receiver<Option<Arc<Completion>>>,
}

impl Job {
    fn completed(&self) -> Option<Arc<Completion>> {
        self.completion.borrow().clone()
    }

    pub(super) async fn wait(&self) -> Result<FoldExportOutcome, FoldJobError> {
        let mut receiver = self.completion.clone();
        loop {
            // No watch Ref survives into changed(). Each waiter owns its cursor.
            let completed = { receiver.borrow_and_update().clone() };
            if let Some(completed) = completed {
                return Ok(completed.outcome.clone());
            }
            receiver.changed().await.map_err(|_| FoldJobError::new(
                FoldJobErrorKind::Internal,
                "Export result channel closed; inspect the chosen output path before retrying",
            ))?;
        }
    }

    pub(super) async fn cancel(&self) -> Result<FoldExportCancelResult, FoldJobError> {
        if let Some(completed) = self.completed() {
            return Ok(FoldExportCancelResult::Finished {
                state: completed.outcome.terminal_state(),
            });
        }
        match self.control.request_cancel() {
            // The domain may finish before its worker is joined. Report the actual
            // receipt, including a join failure, only after that join completes.
            FoldExportCancelResult::Finished { .. } => Ok(FoldExportCancelResult::Finished {
                state: self.wait().await?.terminal_state(),
            }),
            result => Ok(result),
        }
    }
}

#[derive(Default)]
struct Registry {
    jobs: Vec<Arc<Job>>,
    shutting_down: bool,
    restore_blockers: usize,
}

impl Registry {
    fn check_admission(&self) -> Result<(), FoldJobError> {
        if self.shutting_down {
            return Err(FoldJobError::new(
                FoldJobErrorKind::HostUnavailable, "The application is shutting down",
            ));
        }
        if self.restore_blockers > 0 {
            return Err(FoldJobError::new(
                FoldJobErrorKind::Busy, "Library restore is in progress; retry after restore finishes",
            ));
        }
        if self.jobs.iter().filter(|job| job.completed().is_none()).count() >= MAX_ACTIVE_JOBS {
            return Err(FoldJobError::new(
                FoldJobErrorKind::Busy, "Too many fold exports are still running",
            ));
        }
        Ok(())
    }

    fn prune(&mut self, now: Instant) {
        // Active jobs have no TTL and can never be evicted to make room.
        self.jobs.retain(|job| job.completed().is_none_or(|result| {
            now.saturating_duration_since(result.finished_at) < FINISHED_TTL
        }));
        let mut finished: Vec<_> = self.jobs.iter().filter_map(|job| {
            job.completed().map(|result| (job.id, result.finished_at))
        }).collect();
        finished.sort_unstable_by_key(|(_, at)| *at);
        let excess = finished.len().saturating_sub(MAX_FINISHED_JOBS);
        for (id, _) in finished.into_iter().take(excess) {
            self.jobs.retain(|job| job.id != id);
        }
    }
}

#[derive(Clone, Default)]
pub(crate) struct FoldExportJobs {
    registry: Arc<Mutex<Registry>>,
}

impl FoldExportJobs {
    fn lock(&self) -> Result<MutexGuard<'_, Registry>, FoldJobError> {
        self.registry.lock().map_err(|_| FoldJobError::new(
            FoldJobErrorKind::Internal, "Fold export registry is unavailable",
        ))
    }

    pub(super) fn start<R: Runtime>(
        &self,
        window: WebviewWindow<R>,
        database: Arc<AexusDatabase>,
        owner: OwnerToken,
        request: FoldExportRequest,
    ) -> Result<FoldExportJob, FoldJobError> {
        let id = Uuid::new_v4();
        let control = Arc::new(FoldExportControl::new());
        let (sender, receiver) = watch::channel(None);
        if !owner.attach(&control) {
            return Err(FoldJobError::new(
                FoldJobErrorKind::HostUnavailable, "The fold export owner has closed",
            ));
        }
        let job = Arc::new(Job {
            id, owner: Some(owner), database: Arc::downgrade(&database),
            control: Arc::clone(&control), completion: receiver,
        });
        {
            let mut registry = self.lock()?;
            registry.prune(Instant::now());
            registry.check_admission()?;
            if registry.jobs.iter().any(|job| job.id == id) {
                return Err(FoldJobError::new(
                    FoldJobErrorKind::Internal, "Could not allocate a unique fold export job",
                ));
            }
            registry.jobs.push(Arc::clone(&job));
        }

        let worker_control = Arc::clone(&control);
        let worker = tauri::async_runtime::spawn_blocking(move || {
            // Retain the actual caller, never a label-based replacement. Explicit
            // lifecycle hooks still invalidate it while these handles are alive.
            let _original_window = window;
            fold_export::export(&database, &request, &worker_control)
        });
        let jobs = self.clone();
        let _supervisor = tauri::async_runtime::spawn(async move {
            let outcome = match worker.await {
                Ok(Ok(summary)) => FoldExportOutcome::Committed { summary },
                Ok(Err(error)) => FoldExportOutcome::from_domain(error, control.publication()),
                Err(error) => FoldExportOutcome::internal_failure(
                    format!("Fold export worker failed: {error}"), control.publication(),
                ),
            };
            // send_replace retains the result even when no JS waiter exists yet.
            let _ = sender.send_replace(Some(Arc::new(Completion {
                outcome, finished_at: Instant::now(),
            })));
            // Prune at completion as well as lookup/start; finished results stay bounded.
            if let Ok(mut registry) = jobs.lock() {
                registry.prune(Instant::now());
            };
        });
        Ok(FoldExportJob { job_id: job.id.to_string() })
    }

    pub(super) fn find(
        &self, job_id: &str, database: &Arc<AexusDatabase>, owner: &OwnerToken,
    ) -> Result<Arc<Job>, FoldJobError> {
        let unavailable = || FoldJobError::new(
            FoldJobErrorKind::JobUnavailable, "Fold export job is expired or belongs to another owner",
        );
        let id = Uuid::parse_str(job_id).map_err(|_| unavailable())?;
        let job = {
            let mut registry = self.lock()?;
            registry.prune(Instant::now());
            registry.jobs.iter().find(|job| job.id == id).cloned().ok_or_else(unavailable)?
        };
        if !Weak::ptr_eq(&job.database, &Arc::downgrade(database))
            || !job.owner.as_ref().is_some_and(|o| o.matches(owner))
        {
            return Err(unavailable());
        }
        Ok(job)
    }

    pub(crate) fn begin_restore_block(&self) {
        let mut registry = self.registry.lock().unwrap_or_else(|e| e.into_inner());
        registry.restore_blockers = registry.restore_blockers.saturating_add(1);
    }

    pub(crate) fn end_restore_block(&self) {
        let mut registry = self.registry.lock().unwrap_or_else(|e| e.into_inner());
        registry.restore_blockers = registry.restore_blockers.saturating_sub(1);
    }

    pub(crate) async fn cancel_active(&self) -> bool {
        self.cancel_active_with_timeout(Duration::from_secs(2)).await
    }

    pub(crate) async fn cancel_active_with_timeout(&self, timeout: Duration) -> bool {
        let active: Vec<Arc<Job>> = {
            let registry = match self.registry.lock() {
                Ok(registry) => registry,
                Err(poisoned) => poisoned.into_inner(),
            };
            registry
                .jobs
                .iter()
                .filter(|job| job.completed().is_none())
                .cloned()
                .collect()
        };
        for job in &active {
            let _ = job.control.request_cancel();
        }
        let drained = tokio::time::timeout(timeout, async {
            for job in &active {
                let _ = job.wait().await;
            }
        })
        .await
        .is_ok();
        if !drained {
            return false;
        }
        let registry = self.registry.lock().unwrap_or_else(|e| e.into_inner());
        registry.jobs.iter().all(|job| job.completed().is_some())
    }

    pub(crate) fn cancel_all(&self) {
        let controls = {
            let mut registry = match self.registry.lock() {
                Ok(registry) => registry,
                Err(poisoned) => poisoned.into_inner(),
            };
            registry.shutting_down = true;
            registry.jobs.iter().map(|job| Arc::clone(&job.control)).collect::<Vec<_>>()
        };
        // Shutdown requests cancellation; it cannot interrupt a synchronous PDF call
        // or revoke publication that already won the domain's atomic gate.
        for control in controls {
            let _ = control.request_cancel();
        }
    }

    #[cfg(test)]
    pub(crate) fn is_shutting_down(&self) -> bool {
        self.registry
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .shutting_down
    }

    #[cfg(test)]
    pub(crate) fn start_stub_job_for_test(&self) -> Result<TestFoldJobHandle, FoldJobError> {
        let id = Uuid::new_v4();
        let control = Arc::new(FoldExportControl::new());
        let (sender, receiver) = watch::channel(None);
        let job = Arc::new(Job {
            id,
            owner: None,
            database: Weak::new(),
            control: Arc::clone(&control),
            completion: receiver,
        });
        let mut registry = self.lock()?;
        registry.prune(Instant::now());
        registry.check_admission()?;
        registry.jobs.push(job);
        Ok(TestFoldJobHandle { control, sender })
    }
}

#[cfg(test)]
pub(crate) struct TestFoldJobHandle {
    control: Arc<FoldExportControl>,
    sender: watch::Sender<Option<Arc<Completion>>>,
}

#[cfg(test)]
impl TestFoldJobHandle {
    pub(crate) fn is_cancelled(&self) -> bool {
        matches!(
            self.control.state(),
            aexus_core::fold_export::FoldExportState::CancelRequested
                | aexus_core::fold_export::FoldExportState::Cancelled
        )
    }

    pub(crate) fn finish(&self) {
        let _ = self.sender.send_replace(Some(Arc::new(Completion {
            outcome: FoldExportOutcome::internal_failure(
                "cancelled",
                self.control.publication(),
            ),
            finished_at: Instant::now(),
        })));
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn cancel_active_keeps_registry_open_for_future_exports() {
        let jobs = FoldExportJobs::default();
        assert!(jobs.cancel_active().await);
        assert!(!jobs.is_shutting_down());
        let stub = jobs.start_stub_job_for_test().expect("registry stays open");
        stub.finish();
    }

    #[tokio::test]
    async fn restore_block_prevents_admission_and_cancel_active_reports_timeout() {
        let jobs = FoldExportJobs::default();
        let stub = jobs.start_stub_job_for_test().unwrap();

        jobs.begin_restore_block();
        let blocked = jobs.start_stub_job_for_test();
        assert!(blocked.is_err(), "new fold exports must be blocked during restore");

        assert!(
            !jobs
                .cancel_active_with_timeout(Duration::from_millis(40))
                .await,
            "stuck active job must report timeout as false"
        );
        assert!(stub.is_cancelled());

        stub.finish();
        assert!(
            jobs.cancel_active_with_timeout(Duration::from_millis(100))
                .await,
            "once active job finishes, cancel_active must report true"
        );

        jobs.end_restore_block();
        let next = jobs
            .start_stub_job_for_test()
            .expect("admission must resume once restore block ends");
        next.finish();
    }
}
