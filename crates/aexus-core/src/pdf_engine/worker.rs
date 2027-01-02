use super::{bind_pdfium, render_cache::SourceStamp, PdfDocument, Pdfium};
use anyhow::{anyhow, Context, Result};
use std::collections::VecDeque;
use std::path::Path;
use std::sync::{atomic::{AtomicBool, Ordering}, mpsc, Arc, Condvar, Mutex};
use std::time::{Duration, Instant};

pub(super) type Foreground = Arc<AtomicBool>;
pub(super) const CAPACITY: usize = 64;
pub(super) const PREFETCH_LIMIT: usize = 48;
const MAX_CACHED_DOCS: usize = 3;
const DOC_IDLE_TTL: Duration = Duration::from_secs(30);

pub(super) struct PdfWorker<'a> {
    pdfium: &'a Pdfium,
    docs: VecDeque<(SourceStamp, PdfDocument<'a>)>,
    last_doc_use: Option<Instant>,
}

impl<'a> PdfWorker<'a> {
    fn new(pdfium: &'a Pdfium) -> Self {
        Self {
            pdfium,
            docs: VecDeque::with_capacity(MAX_CACHED_DOCS),
            last_doc_use: None,
        }
    }

    pub(super) fn pdfium(&self) -> &'a Pdfium {
        self.pdfium
    }

    pub(super) fn with_document<T>(
        &mut self,
        path: &Path,
        known_stamp: Option<&SourceStamp>,
        work: impl FnOnce(&PdfDocument<'a>) -> Result<T>,
    ) -> Result<T> {
        let stamp = known_stamp.cloned().or_else(|| SourceStamp::read(path));
        let Some(stamp) = stamp else {
            let doc = self
                .pdfium
                .load_pdf_from_file(path, None)
                .map_err(|e| anyhow!("open PDF {}: {e}", path.display()))?;
            return work(&doc);
        };
        if let Some(pos) = self.docs.iter().position(|(cached, _)| *cached == stamp) {
            let entry = self.docs.remove(pos).expect("valid cached PDF index");
            self.docs.push_back(entry);
            self.last_doc_use = Some(Instant::now());
            return work(&self.docs.back().expect("just pushed PDF").1);
        }
        self.docs.retain(|(cached, _)| cached.path() != stamp.path());
        while self.docs.len() >= MAX_CACHED_DOCS {
            self.docs.pop_front();
        }
        let doc = self
            .pdfium
            .load_pdf_from_file(path, None)
            .map_err(|e| anyhow!("open PDF {}: {e}", path.display()))?;
        self.docs.push_back((stamp, doc));
        self.last_doc_use = Some(Instant::now());
        work(&self.docs.back().expect("just cached PDF").1)
    }

    fn idle_wait(&mut self, now: Instant) -> Option<Duration> {
        let last = self.last_doc_use?;
        let idle = now.saturating_duration_since(last);
        if idle >= DOC_IDLE_TTL {
            self.docs.clear();
            self.last_doc_use = None;
            return None;
        }
        Some(DOC_IDLE_TTL.saturating_sub(idle))
    }
}

type Work = Box<dyn FnOnce(Result<&mut PdfWorker<'_>, &str>) + Send>;
struct Job { foreground: Foreground, work: Work }

#[derive(Default)]
struct State { jobs: VecDeque<Job>, closed: bool }

#[derive(Default)]
struct Queue { state: Mutex<State>, changed: Condvar }

impl Queue {
    fn push(&self, job: Job) -> Result<()> {
        let mut state = self.state.lock().unwrap_or_else(|e| e.into_inner());
        loop {
            anyhow::ensure!(!state.closed, "PDF worker stopped");
            let foreground = job.foreground.load(Ordering::Acquire);
            let limit = if foreground { CAPACITY } else { PREFETCH_LIMIT };
            if state.jobs.len() < limit {
                state.jobs.push_back(job);
                self.changed.notify_all();
                return Ok(());
            }
            state = self.changed.wait(state).unwrap_or_else(|e| e.into_inner());
        }
    }

    fn next(&self) -> Job {
        self.next_with_idle(|| None)
    }

    fn next_with_idle(&self, mut doc_idle: impl FnMut() -> Option<Duration>) -> Job {
        let mut state = self.state.lock().unwrap_or_else(|e| e.into_inner());
        while state.jobs.is_empty() {
            // Cache hits bypass the queue. Recheck the last access time after
            // each wake, and stop scheduling wakeups once all entries are gone.
            let cache_wait = super::render_cache::idle_wait();
            let handle_wait = doc_idle();
            let wait = match (cache_wait, handle_wait) {
                (Some(a), Some(b)) => Some(a.min(b)),
                (a, b) => a.or(b),
            };
            state = match wait {
                Some(delay) => self.changed.wait_timeout(state, delay).unwrap_or_else(|e| e.into_inner()).0,
                None => self.changed.wait(state).unwrap_or_else(|e| e.into_inner()),
            };
        }
        let index = state.jobs.iter().position(|j| j.foreground.load(Ordering::Acquire)).unwrap_or(0);
        let job = state.jobs.remove(index).expect("nonempty PDF queue");
        self.changed.notify_all();
        job
    }
}

// A missing runtime may be installed later. Retry both thread startup and binding on demand.
const RETRY_DELAY: Duration = Duration::from_secs(1);
struct Retry<T> { value: Option<T>, failure: Option<(Instant, String)> }

impl<T> Retry<T> {
    const fn new() -> Self { Self { value: None, failure: None } }

    fn get(&mut self, now: Instant, init: impl FnOnce() -> Result<T>) -> Result<&T, &str> {
        if self.value.is_none() && self.failure.as_ref().is_none_or(|(at, _)| now.duration_since(*at) >= RETRY_DELAY) {
            match init() {
                Ok(value) => { self.value = Some(value); self.failure = None; }
                Err(error) => self.failure = Some((now, format!("{error:#}"))),
            }
        }
        self.value.as_ref().ok_or_else(|| self.failure.as_ref().expect("failed PDF initialization").1.as_str())
    }
}

// If native work unwinds, dropping queued closures disconnects every waiting reply channel.
struct Owner(Arc<Queue>);
impl Owner {
    fn run(self) -> ! {
        let mut engine = Retry::new();
        let (pdfium, first_job) = loop {
            let job = self.0.next();
            if let Err(err) = engine.get(Instant::now(), bind_pdfium) {
                (job.work)(Err(err));
                continue;
            }
            let bound = engine.value.take().expect("bound pdfium");
            break (bound, job);
        };
        let mut worker = PdfWorker::new(&pdfium);
        (first_job.work)(Ok(&mut worker));
        loop {
            let job = self.0.next_with_idle(|| worker.idle_wait(Instant::now()));
            (job.work)(Ok(&mut worker));
        }
    }
}

impl Drop for Owner {
    fn drop(&mut self) {
        let mut state = self.0.state.lock().unwrap_or_else(|e| e.into_inner());
        state.closed = true;
        state.jobs.clear();
        self.0.changed.notify_all();
    }
}

static WORKER: Mutex<Retry<Arc<Queue>>> = Mutex::new(Retry::new());

fn queue() -> Result<Arc<Queue>> {
    let mut worker = WORKER.lock().unwrap_or_else(|e| e.into_inner());
    if worker.value.as_ref().is_some_and(|q| q.state.lock().unwrap_or_else(|e| e.into_inner()).closed) {
        worker.value = None;
        worker.failure = Some((Instant::now(), "PDF worker stopped".into()));
    }
    worker.get(Instant::now(), || {
        let queue = Arc::new(Queue::default());
        let owner = Owner(Arc::clone(&queue));
        let _owner = std::thread::Builder::new().name("aexus-pdfium".into()).spawn(move || owner.run())?;
        Ok(queue)
    }).cloned().map_err(|e| anyhow!("PDF worker: {e}"))
}

pub(super) fn promote(foreground: &Foreground) {
    if !foreground.swap(true, Ordering::AcqRel) {
        wake_idle();
    }
}

pub(super) fn wake_idle() {
    let worker = WORKER.lock().unwrap_or_else(|e| e.into_inner());
    if let Some(queue) = &worker.value {
        let _guard = queue.state.lock().unwrap_or_else(|e| e.into_inner());
        queue.changed.notify_all();
    }
}

pub(super) fn with_pdfium<T: Send + 'static>(work: impl FnOnce(&Pdfium) -> Result<T> + Send + 'static) -> Result<T> {
    with_priority(Arc::new(AtomicBool::new(true)), work)
}

pub(super) fn with_priority<T: Send + 'static>(foreground: Foreground,
    work: impl FnOnce(&Pdfium) -> Result<T> + Send + 'static) -> Result<T> {
    with_worker_priority(foreground, move |worker| work(worker.pdfium()))
}

pub(super) fn with_worker<T: Send + 'static>(
    work: impl FnOnce(&mut PdfWorker<'_>) -> Result<T> + Send + 'static,
) -> Result<T> {
    with_worker_priority(Arc::new(AtomicBool::new(true)), work)
}

pub(super) fn with_worker_priority<T: Send + 'static>(
    foreground: Foreground,
    work: impl FnOnce(&mut PdfWorker<'_>) -> Result<T> + Send + 'static,
) -> Result<T> {
    let queue = queue()?;
    let (reply, result) = mpsc::sync_channel(1);
    queue.push(Job { foreground, work: Box::new(move |worker| {
        let _ = reply.send(worker.map_err(|e| anyhow!("{e}")).and_then(work));
    }) })?;
    result.recv().context("PDF worker stopped")?
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn failed_binding_retries_once_after_the_delay_and_keeps_success() {
        let mut state = Retry::new();
        let now = Instant::now();
        let first = state.get(now, || anyhow::bail!("runtime missing"));
        assert_eq!(first, Err("runtime missing"));
        assert_eq!(state.get(now, || panic!("throttled bind")), Err("runtime missing"));
        assert_eq!(state.get(now + RETRY_DELAY, || Ok(7)), Ok(&7));
        assert_eq!(state.get(now + RETRY_DELAY, || panic!("already bound")), Ok(&7));
    }

    #[test]
    fn promoted_prefetch_beats_older_background_work() -> Result<()> {
        let queue = Queue::default();
        let flags = [false, false, true].map(|f| Arc::new(AtomicBool::new(f)));
        for flag in &flags {
            queue.push(Job { foreground: Arc::clone(flag), work: Box::new(|_| {}) })?;
        }
        promote(&flags[1]);
        for index in [1, 2, 0] {
            assert!(Arc::ptr_eq(&queue.next().foreground, &flags[index]));
        }
        Ok(())
    }

    #[test]
    fn closing_owner_disconnects_queued_calls() -> Result<()> {
        let queue = Arc::new(Queue::default());
        let (sent, received) = mpsc::channel::<()>();
        let job = || Job { foreground: Arc::new(AtomicBool::new(true)), work: Box::new(|_| {}) };
        queue.push(Job { work: Box::new(move |_| drop(sent)), ..job() })?;
        drop(Owner(Arc::clone(&queue)));
        assert!(received.recv().is_err());
        assert!(queue.push(job()).is_err());
        Ok(())
    }
}
