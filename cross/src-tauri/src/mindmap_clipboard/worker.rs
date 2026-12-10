//! One bounded native owner; dropping a waiter abandons work before publication.
use super::{image, perform, ClipboardWrite, MindmapClipboardSnapshot, Owner, RawSnapshot};
use anyhow::{bail, Context, Result};
use std::sync::{
    atomic::{AtomicU8, Ordering},
    mpsc::{self, Receiver, SyncSender, TrySendError},
    Arc, Mutex,
};
use std::time::{Duration, Instant};
use tokio::sync::oneshot;

const MAX_PENDING_JOBS: usize = 4;
const QUEUE_WAIT: Duration = Duration::from_secs(5);
const RESULT_WAIT: Duration = Duration::from_secs(30);

#[repr(u8)]
enum Phase {
    Queued,
    Preparing,
    Publishing,
    Abandoned,
}

#[derive(Clone)]
pub(super) struct Token(Arc<AtomicU8>);

impl Token {
    fn start(&self) -> bool {
        self.0.compare_exchange(
            Phase::Queued as u8, Phase::Preparing as u8, Ordering::AcqRel, Ordering::Acquire,
        ).is_ok()
    }

    pub(super) fn active(&self) -> Result<()> {
        if self.0.load(Ordering::Acquire) == Phase::Abandoned as u8 {
            bail!("剪贴板请求已取消");
        }
        Ok(())
    }

    // This is the irreversible boundary, immediately before replacing OS contents.
    pub(super) fn begin_write(&self) -> Result<()> {
        self.0.compare_exchange(
            Phase::Preparing as u8, Phase::Publishing as u8, Ordering::AcqRel, Ordering::Acquire,
        ).map_err(|_| anyhow::anyhow!("剪贴板写入在发布前已取消"))?;
        Ok(())
    }

    fn abandon(&self) {
        let mut phase = self.0.load(Ordering::Acquire);
        while phase == Phase::Queued as u8 || phase == Phase::Preparing as u8 {
            match self.0.compare_exchange_weak(
                phase, Phase::Abandoned as u8, Ordering::AcqRel, Ordering::Acquire,
            ) {
                Ok(_) => break,
                Err(current) => phase = current,
            }
        }
    }
}

struct CancelOnDrop(Token);

impl Drop for CancelOnDrop {
    fn drop(&mut self) {
        self.0.abandon();
    }
}

pub(super) enum Action {
    Read(Owner),
    Write(Owner, ClipboardWrite),
}

pub(super) enum NativeReply {
    Read(RawSnapshot),
    Written,
}

pub(super) enum Reply {
    Read(MindmapClipboardSnapshot),
    Written,
}

struct Job {
    action: Action,
    token: Token,
    deadline: Instant,
    reply: oneshot::Sender<Result<Reply>>,
}

static OWNER: Mutex<Option<SyncSender<Job>>> = Mutex::new(None);

fn interrupted(writing: bool, token: &Token) -> &'static str {
    if writing && token.0.load(Ordering::Acquire) == Phase::Publishing as u8 {
        "剪贴板后台线程中断，写入结果未知；请勿自动重试或删除源内容"
    } else {
        "剪贴板后台线程中断，未收到操作结果"
    }
}

pub(super) async fn request(action: Action) -> Result<Reply> {
    let writing = matches!(&action, Action::Write(..));
    let token = Token(Arc::new(AtomicU8::new(Phase::Queued as u8)));
    let _cancel = CancelOnDrop(token.clone());
    let deadline = Instant::now() + QUEUE_WAIT;
    let (reply, mut receiver) = oneshot::channel();
    submit(Job { action, token: token.clone(), deadline, reply })?;
    let queue_remaining = deadline.saturating_duration_since(Instant::now());
    match tokio::time::timeout(queue_remaining, &mut receiver).await {
        Ok(reply) => reply.with_context(|| interrupted(writing, &token))?,
        Err(_) => {
            if token.0.compare_exchange(
                Phase::Queued as u8, Phase::Abandoned as u8, Ordering::AcqRel, Ordering::Acquire,
            ).is_ok() {
                bail!("剪贴板请求排队超时，请重试");
            }
            match tokio::time::timeout(RESULT_WAIT, &mut receiver).await {
                Ok(reply) => reply.with_context(|| interrupted(writing, &token))?,
                Err(_) => {
                    // Drop cancels preparation, but cannot undo a started OS publication.
                    token.abandon();
                    if writing && token.0.load(Ordering::Acquire) == Phase::Publishing as u8 {
                        bail!("等待剪贴板写入结果超时，写入可能已发生；请勿自动重试或删除源内容");
                    }
                    bail!("等待剪贴板结果超时，请重试");
                }
            }
        }
    }
}

fn submit(job: Job) -> Result<()> {
    let mut owner = match OWNER.lock() {
        Ok(owner) => owner,
        Err(poisoned) => poisoned.into_inner(),
    };
    if owner.is_none() {
        *owner = Some(start_owner()?);
    }
    let Some(sender) = owner.as_ref() else {
        bail!("剪贴板后台线程不可用");
    };
    match sender.try_send(job) {
        Ok(()) => Ok(()),
        Err(TrySendError::Full(_)) => bail!("剪贴板请求过多，请稍后重试"),
        Err(TrySendError::Disconnected(job)) => {
            // Only a definitely unqueued job is retried; timeouts never restart the owner.
            *owner = None;
            let sender = start_owner()?;
            match sender.try_send(job) {
                Ok(()) => {
                    *owner = Some(sender);
                    Ok(())
                }
                Err(TrySendError::Full(_)) => {
                    *owner = Some(sender);
                    bail!("剪贴板请求过多，请稍后重试");
                }
                Err(TrySendError::Disconnected(_)) => bail!("剪贴板后台线程已关闭"),
            }
        }
    }
}

fn start_owner() -> Result<SyncSender<Job>> {
    let (sender, receiver) = mpsc::sync_channel(MAX_PENDING_JOBS);
    drop(std::thread::Builder::new()
        .name("aexus-clipboard".into())
        .spawn(move || run(receiver))
        .context("无法启动剪贴板后台线程")?);
    Ok(sender)
}

fn run(receiver: Receiver<Job>) {
    while let Ok(job) = receiver.recv() {
        if job.reply.is_closed() {
            job.token.abandon();
            continue;
        }
        if Instant::now() >= job.deadline {
            let _ = job.reply.send(Err(anyhow::anyhow!("剪贴板请求排队超时，请重试")));
            continue;
        }
        if !job.token.start() {
            continue;
        }
        if Instant::now() >= job.deadline {
            let _ = job.reply.send(Err(anyhow::anyhow!("剪贴板请求排队超时，请重试")));
            continue;
        }
        #[cfg(target_os = "macos")]
        let result = objc2::rc::autoreleasepool(|_| perform(job.action, &job.token));
        #[cfg(not(target_os = "macos"))]
        let result = perform(job.action, &job.token);
        // Native locks and the macOS pool end before decoding. Keeping decoding here
        // also bounds in-flight image work to one snapshot, independently of IPC callers.
        let result = result.and_then(|reply| match reply {
            NativeReply::Read(raw) => {
                job.token.active()?;
                image::complete(raw).map(Reply::Read)
            }
            NativeReply::Written => Ok(Reply::Written),
        });
        let _ = job.reply.send(result);
    }
}
