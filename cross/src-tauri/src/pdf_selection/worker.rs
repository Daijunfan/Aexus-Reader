//! Serial ownership for PDFKit selections. Only owned Rust data crosses this queue.

use super::mac;
use aexus_core::models::CodableRect;
use anyhow::{Context, Result};
use std::fmt;
use std::path::PathBuf;
use std::sync::{
    atomic::{AtomicU8, Ordering},
    mpsc::{self, Receiver, RecvTimeoutError, SyncSender, TrySendError},
    Arc, Mutex,
};
use std::time::{Duration, Instant};

type SelectionLines = Vec<Vec<CodableRect>>;

// Selections are interactive viewport work: retain at most eight waiting batches
// plus the one owned by PDFKit. Overload rejects promptly instead of growing memory.
const MAX_PENDING_SELECTIONS: usize = 8;
// A stale page must not sit behind another document's parsing indefinitely.
const QUEUE_WAIT_BUDGET: Duration = Duration::from_secs(5);
// This is an additional result-wait window after the initial queue window, not
// a promise that PDFKit can be interrupted or a timer measured inside native code.
const ADMITTED_RESULT_WAIT_BUDGET: Duration = Duration::from_secs(30);

#[repr(u8)]
enum Phase {
    Waiting,
    Admitted,
    Abandoned,
}

#[derive(Debug)]
enum WorkerError {
    Busy,
    QueueExpired,
    ResultWaitExpired,
    Stopped,
}

impl fmt::Display for WorkerError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(match self {
            Self::Busy => "[aexus.pdf-selection.busy] 系统 PDF 选区请求过多，请稍后重试",
            Self::QueueExpired => "[aexus.pdf-selection.queue-expired] 系统 PDF 选区排队超时，请重试",
            Self::ResultWaitExpired => "等待系统 PDF 选区结果超时，解析可能仍在后台运行",
            Self::Stopped => "系统 PDF 选区读取中断",
        })
    }
}

impl std::error::Error for WorkerError {}

struct Job {
    path: PathBuf,
    page_index: usize,
    masks: Vec<CodableRect>,
    queue_deadline: Instant,
    phase: Arc<AtomicU8>,
    reply: SyncSender<Result<SelectionLines>>,
}

static OWNER: Mutex<Option<SyncSender<Job>>> = Mutex::new(None);

pub(super) fn selection(
    path: PathBuf,
    page_index: usize,
    masks: Vec<CodableRect>,
) -> Result<SelectionLines> {
    let phase = Arc::new(AtomicU8::new(Phase::Waiting as u8));
    let (reply, result) = mpsc::sync_channel(1);
    let queue_deadline = Instant::now() + QUEUE_WAIT_BUDGET;
    submit(Job {
        path,
        page_index,
        masks,
        queue_deadline,
        phase: Arc::clone(&phase),
        reply,
    })?;

    let queue_wait = queue_deadline.saturating_duration_since(Instant::now());
    match result.recv_timeout(queue_wait) {
        Ok(lines) => lines,
        Err(RecvTimeoutError::Disconnected) => Err(WorkerError::Stopped.into()),
        Err(RecvTimeoutError::Timeout) => {
            // The CAS decides whether this caller can still withdraw queued work.
            // Once admitted, native parsing is never replayed or claimed cancelled.
            if phase
                .compare_exchange(
                    Phase::Waiting as u8,
                    Phase::Abandoned as u8,
                    Ordering::AcqRel,
                    Ordering::Acquire,
                )
                .is_ok()
            {
                return Err(WorkerError::QueueExpired.into());
            }
            match result.recv_timeout(ADMITTED_RESULT_WAIT_BUDGET) {
                Ok(lines) => lines,
                Err(RecvTimeoutError::Disconnected) => Err(WorkerError::Stopped.into()),
                Err(RecvTimeoutError::Timeout) => Err(WorkerError::ResultWaitExpired.into()),
            }
        }
    }
}

fn submit(job: Job) -> Result<()> {
    // Holding the slot through try_send keeps reconnects linear: a caller cannot
    // clear a newer sender installed by another caller. Waiting happens outside it.
    let mut owner = match OWNER.lock() {
        Ok(owner) => owner,
        Err(poisoned) => poisoned.into_inner(),
    };
    if owner.is_none() {
        *owner = Some(start_owner()?);
    }
    let Some(sender) = owner.as_ref() else {
        return Err(WorkerError::Stopped.into());
    };
    match sender.try_send(job) {
        Ok(()) => Ok(()),
        Err(TrySendError::Full(_)) => Err(WorkerError::Busy.into()),
        Err(TrySendError::Disconnected(job)) => {
            // A rejected job never reached the old thread. Restart once; an
            // admitted or timed-out job is not retried, and a full queue stays full.
            *owner = None;
            let sender = start_owner()?;
            match sender.try_send(job) {
                Ok(()) => {
                    *owner = Some(sender);
                    Ok(())
                }
                Err(TrySendError::Full(_)) => {
                    *owner = Some(sender);
                    Err(WorkerError::Busy.into())
                }
                Err(TrySendError::Disconnected(_)) => Err(WorkerError::Stopped.into()),
            }
        }
    }
}

fn start_owner() -> Result<SyncSender<Job>> {
    let (sender, receiver) = mpsc::sync_channel(MAX_PENDING_SELECTIONS);
    drop(
        std::thread::Builder::new()
            .name("aexus-pdf-selection".into())
            .spawn(move || run(receiver))
            .context("无法启动系统 PDF 选区后台线程")?,
    );
    Ok(sender)
}

fn run(receiver: Receiver<Job>) {
    while let Ok(job) = receiver.recv() {
        if Instant::now() >= job.queue_deadline {
            let _ = job.reply.send(Err(WorkerError::QueueExpired.into()));
            continue;
        }
        if job
            .phase
            .compare_exchange(
                Phase::Waiting as u8,
                Phase::Admitted as u8,
                Ordering::AcqRel,
                Ordering::Acquire,
            )
            .is_err()
        {
            continue;
        }
        // Admission is the cancellation boundary. Recheck its queue budget;
        // this does not create an interruptible deadline for the native call.
        if Instant::now() >= job.queue_deadline {
            let _ = job.reply.send(Err(WorkerError::QueueExpired.into()));
            continue;
        }
        let lines = objc2::rc::autoreleasepool(|_| {
            mac::selection(&job.path, job.page_index, &job.masks)
        });
        let _ = job.reply.send(lines);
    }
}
