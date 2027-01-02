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

struct CachedEntry<D> {
    stamp: SourceStamp,
    doc: D,
    last_used: Instant,
}

struct DocumentCache<D> {
    entries: VecDeque<CachedEntry<D>>,
}

impl<D> DocumentCache<D> {
    fn new() -> Self {
        Self {
            entries: VecDeque::with_capacity(MAX_CACHED_DOCS),
        }
    }

    fn with_document<T>(
        &mut self,
        path: &Path,
        now: Instant,
        load: impl FnOnce() -> Result<D>,
        work: impl FnOnce(&D) -> Result<T>,
    ) -> Result<T> {
        self.evict_expired(now);
        let Some(stamp) = SourceStamp::read(path) else {
            self.evict_path(path);
            let doc = load()?;
            return work(&doc);
        };
        if let Some(pos) = self.entries.iter().position(|entry| entry.stamp == stamp) {
            let mut entry = self.entries.remove(pos).expect("valid cached PDF index");
            entry.last_used = now;
            self.entries.push_back(entry);
            return work(&self.entries.back().expect("just pushed PDF").doc);
        }
        self.entries.retain(|entry| entry.stamp.path() != stamp.path());
        while self.entries.len() >= MAX_CACHED_DOCS {
            self.entries.pop_front();
        }
        let doc = load()?;
        self.entries.push_back(CachedEntry {
            stamp,
            doc,
            last_used: now,
        });
        work(&self.entries.back().expect("just cached PDF").doc)
    }

    fn evict_path(&mut self, path: &Path) {
        let canonical = path.canonicalize().ok();
        self.entries.retain(|entry| {
            entry.stamp.path() != path && canonical.as_deref() != Some(entry.stamp.path())
        });
    }

    fn clear(&mut self) {
        self.entries.clear();
    }

    fn evict_expired(&mut self, now: Instant) -> Option<Duration> {
        self.entries
            .retain(|entry| now.saturating_duration_since(entry.last_used) < DOC_IDLE_TTL);
        self.entries
            .iter()
            .map(|entry| DOC_IDLE_TTL.saturating_sub(now.saturating_duration_since(entry.last_used)))
            .min()
    }
}

pub(super) struct PdfWorker<'a> {
    pdfium: &'a Pdfium,
    docs: DocumentCache<PdfDocument<'a>>,
}

impl<'a> PdfWorker<'a> {
    fn new(pdfium: &'a Pdfium) -> Self {
        Self {
            pdfium,
            docs: DocumentCache::new(),
        }
    }

    pub(super) fn pdfium(&self) -> &'a Pdfium {
        self.pdfium
    }

    pub(super) fn with_document<T>(
        &mut self,
        path: &Path,
        work: impl FnOnce(&PdfDocument<'a>) -> Result<T>,
    ) -> Result<T> {
        let pdfium = self.pdfium;
        self.docs.with_document(
            path,
            Instant::now(),
            || {
                pdfium
                    .load_pdf_from_file(path, None)
                    .map_err(|e| anyhow!("open PDF {}: {e}", path.display()))
            },
            work,
        )
    }

    pub(super) fn evict_document(&mut self, path: &Path) {
        self.docs.evict_path(path);
    }

    pub(super) fn clear_documents(&mut self) {
        self.docs.clear();
    }

    fn idle_wait(&mut self, now: Instant) -> Option<Duration> {
        self.docs.evict_expired(now)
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

fn running_queue() -> Option<Arc<Queue>> {
    let worker = WORKER.lock().unwrap_or_else(|e| e.into_inner());
    let queue = worker.value.as_ref()?;
    if queue.state.lock().unwrap_or_else(|e| e.into_inner()).closed {
        return None;
    }
    Some(Arc::clone(queue))
}

fn run_if_started(work: impl FnOnce(&mut PdfWorker<'_>) + Send + 'static) {
    let Some(queue) = running_queue() else { return };
    let (reply, done) = mpsc::sync_channel(1);
    let job = Job {
        foreground: Arc::new(AtomicBool::new(true)),
        work: Box::new(move |worker| {
            if let Ok(worker) = worker {
                work(worker);
            }
            let _ = reply.send(());
        }),
    };
    if queue.push(job).is_ok() {
        let _ = done.recv();
    }
}

pub fn evict_document(path: &Path) {
    let owned = path.to_owned();
    run_if_started(move |worker| worker.evict_document(&owned));
}

pub fn clear_documents() {
    run_if_started(|worker| worker.clear_documents());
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

    #[test]
    fn document_cache_evicts_entries_independently_and_by_path() -> Result<()> {
        let file_a = tempfile::NamedTempFile::new()?;
        let file_b = tempfile::NamedTempFile::new()?;
        let mut cache = DocumentCache::<u32>::new();
        let t0 = Instant::now();
        let mut loads = 0u32;

        let val_a = cache.with_document(
            file_a.path(),
            t0,
            || { loads += 1; Ok(loads) },
            |v| Ok(*v),
        )?;
        assert_eq!(val_a, 1);

        let t1 = t0 + Duration::from_secs(20);
        let val_b = cache.with_document(
            file_b.path(),
            t1,
            || { loads += 1; Ok(loads) },
            |v| Ok(*v),
        )?;
        assert_eq!(val_b, 2);

        // At t0 + 31s, file_a has expired (>30s idle), while file_b is only 11s idle.
        let t2 = t0 + Duration::from_secs(31);
        let next_wait = cache.evict_expired(t2);
        assert!(next_wait.is_some());
        assert_eq!(cache.entries.len(), 1);
        assert_eq!(cache.entries[0].doc, 2);

        // Explicit path eviction removes file_b immediately.
        cache.evict_path(file_b.path());
        assert!(cache.entries.is_empty());
        assert_eq!(cache.evict_expired(t2), None);
        Ok(())
    }

    #[test]
    fn document_cache_reloads_when_file_stamp_changes() -> Result<()> {
        let file = tempfile::NamedTempFile::new()?;
        std::fs::write(file.path(), b"v1")?;
        let mut cache = DocumentCache::<u32>::new();
        let t0 = Instant::now();
        let mut loads = 0u32;

        let first = cache.with_document(
            file.path(),
            t0,
            || { loads += 1; Ok(loads) },
            |v| Ok(*v),
        )?;
        let hit = cache.with_document(
            file.path(),
            t0 + Duration::from_secs(1),
            || { loads += 1; Ok(loads) },
            |v| Ok(*v),
        )?;
        assert_eq!((first, hit), (1, 1));

        std::fs::write(file.path(), b"version-2-longer")?;
        let reloaded = cache.with_document(
            file.path(),
            t0 + Duration::from_secs(2),
            || { loads += 1; Ok(loads) },
            |v| Ok(*v),
        )?;
        assert_eq!(reloaded, 2);
        assert_eq!(cache.entries.len(), 1);
        Ok(())
    }
}
