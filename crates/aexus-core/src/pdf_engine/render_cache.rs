use super::{target_width, PdfPageLink, PdfPngTile, PdfTextSpan};
use std::collections::VecDeque;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, MutexGuard};
use std::time::{Duration, Instant, SystemTime};

const MAX_BYTES: usize = 96 * 1024 * 1024;
const MAX_ENTRIES: usize = 128;
const WARM_SPANS: usize = 32;

#[derive(Clone, Debug, PartialEq, Eq, Hash, serde::Serialize, serde::Deserialize)]
pub(crate) struct SourceStamp {
    path: PathBuf,
    length: u64,
    modified: SystemTime,
    created: Option<SystemTime>,
    #[cfg(unix)]
    identity: (u64, u64, i64, i64),
    #[cfg(windows)]
    identity: (u64, [u8; 16], i64),
}

impl SourceStamp {
    pub(crate) fn path(&self) -> &Path {
        &self.path
    }

    pub(crate) fn read(path: &Path) -> Option<Self> {
        let path = path.canonicalize().ok()?;
        #[cfg(windows)]
        let file = std::fs::File::open(&path).ok()?;
        #[cfg(windows)]
        let metadata = file.metadata().ok()?;
        #[cfg(not(windows))]
        let metadata = path.metadata().ok()?;
        if !metadata.is_file() {
            return None;
        }
        Some(Self {
            path,
            length: metadata.len(),
            modified: metadata.modified().ok()?,
            created: metadata.created().ok(),
            #[cfg(windows)]
            identity: windows_identity(&file),
            #[cfg(unix)]
            identity: {
                use std::os::unix::fs::MetadataExt;
                (metadata.dev(), metadata.ino(), metadata.ctime(), metadata.ctime_nsec())
            },
        })
    }
}

#[cfg(windows)]
fn windows_identity(file: &std::fs::File) -> (u64, [u8; 16], i64) {
    use std::os::windows::io::AsRawHandle;
    use windows::Win32::{Foundation::HANDLE, Storage::FileSystem::{
        FileBasicInfo, FileIdInfo, GetFileInformationByHandleEx, FILE_BASIC_INFO, FILE_ID_INFO,
    }};
    let handle = HANDLE(file.as_raw_handle());
    let mut id = FILE_ID_INFO::default();
    let mut basic = FILE_BASIC_INFO::default();
    // Query FileIdInfo and FileBasicInfo independently so non-NTFS volumes (exFAT, FAT32, SMB)
    // that omit 128-bit file IDs still retain caching via length + timestamps.
    let (vol, file_id) = unsafe {
        if GetFileInformationByHandleEx(
            handle,
            FileIdInfo,
            std::ptr::from_mut(&mut id).cast(),
            std::mem::size_of::<FILE_ID_INFO>() as u32,
        )
        .is_ok()
        {
            (id.VolumeSerialNumber, id.FileId.Identifier)
        } else {
            (0, [0u8; 16])
        }
    };
    let change_time = unsafe {
        if GetFileInformationByHandleEx(
            handle,
            FileBasicInfo,
            std::ptr::from_mut(&mut basic).cast(),
            std::mem::size_of::<FILE_BASIC_INFO>() as u32,
        )
        .is_ok()
        {
            basic.ChangeTime
        } else {
            0
        }
    };
    (vol, file_id, change_time)
}

#[derive(Clone, Copy, PartialEq, Eq, Hash)]
pub(super) struct Style {
    pub(super) dark: bool,
    pub(super) paper: [u8; 3],
    pub(super) preserve: bool,
}

impl Style {
    pub(super) fn new(dark: bool, paper: Option<[u8; 3]>, preserve: bool) -> Self {
        Self { dark, paper: paper.unwrap_or(if dark { [34, 34, 36] } else { [255; 3] }), preserve: dark && preserve }
    }
}

struct Entry {
    source: SourceStamp,
    target_width: i32,
    style: Style,
    tile: Arc<PdfPngTile>,
    speculative: bool,
}

impl Entry {
    fn bytes(&self) -> usize {
        self.tile.png.capacity()
            .saturating_add(self.source.path.capacity())
            .saturating_add(std::mem::size_of::<Self>() + std::mem::size_of::<PdfPngTile>() + 2 * std::mem::size_of::<usize>())
    }
}

struct SpanEntry {
    source: SourceStamp,
    page_index: i32,
    spans: Arc<Vec<PdfTextSpan>>,
}

struct LinkEntry {
    source: SourceStamp,
    page_index: i32,
    links: Arc<Vec<PdfPageLink>>,
}

type SpanCache = VecDeque<SpanEntry>;
type LinkCache = VecDeque<LinkEntry>;

#[derive(Default)]
struct RenderCache {
    entries: VecDeque<Entry>,
    bytes: usize,
    spans: SpanCache,
    links: LinkCache,
    last_access: Option<Instant>,
}

impl RenderCache {
    fn get(&mut self, source: &SourceStamp, page_index: i32, scale: f32, style: Style, foreground: bool) -> Option<Arc<PdfPngTile>> {
        let index = self.entries.iter().position(|entry| {
            entry.tile.page_index == page_index
                && entry.style == style
                && entry.source == *source
                && Some(entry.target_width) == target_width(scale, entry.tile.page_width_pt, entry.tile.page_height_pt)
        })?;
        self.last_access = Some(Instant::now());
        let mut entry = self.entries.remove(index)?;
        entry.speculative &= !foreground;
        let tile = Arc::clone(&entry.tile);
        self.entries.push_back(entry);
        Some(tile)
    }

    fn evict(&mut self) {
        // Discard unused prefetches before evicting pages that made it to the viewport.
        let index = self.entries.iter().position(|entry| entry.speculative).unwrap_or(0);
        if let Some(oldest) = self.entries.remove(index) {
            self.bytes -= oldest.bytes();
        }
    }

    fn accept_source(&mut self, source: &SourceStamp) -> bool {
        let mut stamps = self
            .entries
            .iter()
            .map(|e| &e.source)
            .chain(self.spans.iter().map(|e| &e.source))
            .chain(self.links.iter().map(|e| &e.source));
        let Some(old) = stamps.find(|old| old.path == source.path) else {
            return true;
        };
        if old == source {
            return true;
        }
        self.spans.retain(|e| e.source.path != source.path);
        self.links.retain(|e| e.source.path != source.path);
        self.entries.retain(|e| e.source.path != source.path);
        self.bytes = self.entries.iter().map(Entry::bytes).sum();
        true
    }

    fn get_spans(&mut self, source: &SourceStamp, page_index: i32) -> Option<Arc<Vec<PdfTextSpan>>> {
        let index = self.spans.iter().rposition(|e| e.page_index == page_index && e.source == *source)?;
        let entry = self.spans.remove(index)?;
        let spans = Arc::clone(&entry.spans);
        self.spans.push_back(entry);
        self.last_access = Some(Instant::now());
        Some(spans)
    }

    fn insert_spans(&mut self, entry: SpanEntry) -> bool {
        if !self.accept_source(&entry.source) {
            return false;
        }
        self.spans.retain(|e| e.page_index != entry.page_index || e.source != entry.source);
        if self.spans.len() == MAX_ENTRIES {
            self.spans.pop_front();
        }
        self.spans.push_back(entry);
        self.last_access.replace(Instant::now()).is_none()
    }

    fn get_links(&mut self, source: &SourceStamp, page_index: i32) -> Option<Arc<Vec<PdfPageLink>>> {
        let index = self.links.iter().rposition(|e| e.page_index == page_index && e.source == *source)?;
        let entry = self.links.remove(index)?;
        let links = Arc::clone(&entry.links);
        self.links.push_back(entry);
        self.last_access = Some(Instant::now());
        Some(links)
    }

    fn insert_links(&mut self, entry: LinkEntry) -> bool {
        if !self.accept_source(&entry.source) {
            return false;
        }
        self.links.retain(|e| e.page_index != entry.page_index || e.source != entry.source);
        if self.links.len() == MAX_ENTRIES {
            self.links.pop_front();
        }
        self.links.push_back(entry);
        self.last_access.replace(Instant::now()).is_none()
    }

    fn insert(&mut self, entry: Entry) -> bool {
        let bytes = entry.bytes();
        if bytes > MAX_BYTES || !self.accept_source(&entry.source) {
            return false;
        }
        self.entries.retain(|old| {
            !(old.source == entry.source
                && old.tile.page_index == entry.tile.page_index
                && old.target_width == entry.target_width
                && old.style == entry.style)
        });
        self.bytes = self.entries.iter().map(Entry::bytes).sum();
        while self.bytes.saturating_add(bytes) > MAX_BYTES || self.entries.len() >= MAX_ENTRIES {
            self.evict();
        }
        self.bytes += bytes;
        self.entries.push_back(entry);
        self.last_access.replace(Instant::now()).is_none()
    }

    // Match the native 30s / 60s idle tiers. Sleep indefinitely on an empty cache.
    fn idle_wait(&mut self, now: Instant) -> Option<Duration> {
        const TRIM: Duration = Duration::from_secs(30);
        const PURGE: Duration = Duration::from_secs(60);
        const WARM_BYTES: usize = 16 * 1024 * 1024;
        let idle = now.saturating_duration_since(self.last_access?);
        if idle >= PURGE {
            *self = Self::default();
            return None;
        }
        if idle >= TRIM {
            while self.bytes > WARM_BYTES { self.evict(); }
            self.spans.drain(..self.spans.len().saturating_sub(WARM_SPANS));
            self.links.drain(..self.links.len().saturating_sub(WARM_SPANS));
            if self.entries.is_empty() && self.spans.is_empty() && self.links.is_empty() {
                self.last_access = None;
                return None;
            }
        }
        let next = if idle < TRIM { TRIM } else { PURGE };
        Some(next.saturating_sub(idle))
    }
}

fn cache() -> MutexGuard<'static, RenderCache> {
    static CACHE: Mutex<RenderCache> = Mutex::new(RenderCache {
        entries: VecDeque::new(),
        bytes: 0,
        spans: SpanCache::new(),
        links: LinkCache::new(),
        last_access: None,
    });
    CACHE.lock().unwrap_or_else(|e| e.into_inner())
}

pub(super) fn get_cached_spans(source: &SourceStamp, page_index: i32) -> Option<Arc<Vec<PdfTextSpan>>> {
    cache().get_spans(source, page_index)
}

pub(super) fn insert_cached_spans(source: SourceStamp, page_index: i32, spans: Vec<PdfTextSpan>) {
    let wake = cache().insert_spans(SpanEntry {
        source,
        page_index,
        spans: Arc::new(spans),
    });
    if wake {
        super::worker::wake_idle();
    }
}

pub(super) fn insert_cached_links(source: SourceStamp, page_index: i32, links: Vec<PdfPageLink>) {
    let wake = cache().insert_links(LinkEntry {
        source,
        page_index,
        links: Arc::new(links),
    });
    if wake {
        super::worker::wake_idle();
    }
}

pub(super) fn get(source: &SourceStamp, page_index: i32, scale: f32, style: Style, foreground: bool) -> Option<Arc<PdfPngTile>> {
    cache().get(source, page_index, scale, style, foreground)
}

pub(super) fn insert(source: SourceStamp, target_width: i32, style: Style, tile: &Arc<PdfPngTile>, foreground: bool) {
    let wake = cache().insert(Entry {
        source, target_width, style, tile: Arc::clone(tile), speculative: !foreground,
    });
    if wake {
        super::worker::wake_idle();
    }
}

struct InFlightSpans {
    state: Mutex<Option<Result<Arc<Vec<PdfTextSpan>>, String>>>,
    ready: std::sync::Condvar,
}

type InFlightSpanMap = std::collections::HashMap<(SourceStamp, i32), Arc<InFlightSpans>>;

fn inflight_spans() -> &'static Mutex<InFlightSpanMap> {
    static INFLIGHT: std::sync::OnceLock<Mutex<InFlightSpanMap>> = std::sync::OnceLock::new();
    INFLIGHT.get_or_init(|| Mutex::new(std::collections::HashMap::new()))
}

struct InFlightSpanGuard {
    key: (SourceStamp, i32),
    slot: Arc<InFlightSpans>,
    published: bool,
}

impl InFlightSpanGuard {
    fn publish(&mut self, result: Result<Arc<Vec<PdfTextSpan>>, String>) {
        self.published = true;
        *self.slot.state.lock().unwrap_or_else(|e| e.into_inner()) = Some(result);
        self.slot.ready.notify_all();
    }
}

impl Drop for InFlightSpanGuard {
    fn drop(&mut self) {
        {
            let mut map = inflight_spans().lock().unwrap_or_else(|e| e.into_inner());
            if map.get(&self.key).is_some_and(|cur| Arc::ptr_eq(cur, &self.slot)) {
                map.remove(&self.key);
            }
        }
        if !self.published {
            let mut state = self.slot.state.lock().unwrap_or_else(|e| e.into_inner());
            if state.is_none() {
                *state = Some(Err("PDF text extraction aborted".into()));
            }
            self.slot.ready.notify_all();
        }
    }
}

pub(super) fn page_spans(
    path: &Path, page_index: i32, extract: impl FnOnce() -> anyhow::Result<Vec<PdfTextSpan>>,
) -> anyhow::Result<Vec<PdfTextSpan>> {
    let Some(source) = SourceStamp::read(path) else { return extract() };
    if let Some(spans) = cache().get_spans(&source, page_index) {
        return Ok((*spans).clone());
    }
    let key = (source.clone(), page_index);
    let (slot, leader) = {
        let mut map = inflight_spans().lock().unwrap_or_else(|e| e.into_inner());
        if let Some(existing) = map.get(&key) {
            (Arc::clone(existing), false)
        } else {
            let created = Arc::new(InFlightSpans {
                state: Mutex::new(None),
                ready: std::sync::Condvar::new(),
            });
            map.insert(key.clone(), Arc::clone(&created));
            (created, true)
        }
    };
    if !leader {
        let mut guard = slot.state.lock().unwrap_or_else(|e| e.into_inner());
        while guard.is_none() {
            guard = slot.ready.wait(guard).unwrap_or_else(|e| e.into_inner());
        }
        return match guard.as_ref().unwrap() {
            Ok(spans) => Ok((**spans).clone()),
            Err(message) => Err(anyhow::anyhow!("{message}")),
        };
    }

    let mut flight_guard = InFlightSpanGuard {
        key,
        slot: Arc::clone(&slot),
        published: false,
    };
    if let Some(spans) = cache().get_spans(&source, page_index) {
        flight_guard.publish(Ok(Arc::clone(&spans)));
        return Ok((*spans).clone());
    }
    let outcome = (|| -> anyhow::Result<Arc<Vec<PdfTextSpan>>> {
        let spans = extract()?;
        anyhow::ensure!(
            SourceStamp::read(path).as_ref() == Some(&source),
            "PDF source changed during text extraction"
        );
        let shared = Arc::new(spans);
        let entry = SpanEntry {
            source: source.clone(),
            page_index,
            spans: Arc::clone(&shared),
        };
        let wake = cache().insert_spans(entry);
        if wake {
            super::worker::wake_idle();
        }
        Ok(shared)
    })();
    match outcome {
        Ok(shared) => {
            flight_guard.publish(Ok(Arc::clone(&shared)));
            Ok((*shared).clone())
        }
        Err(err) => {
            flight_guard.publish(Err(err.to_string()));
            Err(err)
        }
    }
}

pub(super) fn page_links(
    path: &Path,
    page_index: i32,
    extract: impl FnOnce() -> anyhow::Result<Vec<PdfPageLink>>,
) -> anyhow::Result<Vec<PdfPageLink>> {
    let Some(source) = SourceStamp::read(path) else {
        return extract();
    };
    if let Some(links) = cache().get_links(&source, page_index) {
        return Ok((*links).clone());
    }
    struct InFlightLinks {
        state: Mutex<Option<Result<Arc<Vec<PdfPageLink>>, String>>>,
        ready: std::sync::Condvar,
    }
    type InFlightLinkMap = std::collections::HashMap<(SourceStamp, i32), Arc<InFlightLinks>>;
    static INFLIGHT: std::sync::OnceLock<Mutex<InFlightLinkMap>> = std::sync::OnceLock::new();
    let inflight = INFLIGHT.get_or_init(|| Mutex::new(std::collections::HashMap::new()));
    let key = (source.clone(), page_index);
    let (slot, leader) = {
        let mut map = inflight.lock().unwrap_or_else(|e| e.into_inner());
        if let Some(existing) = map.get(&key) {
            (Arc::clone(existing), false)
        } else {
            let created = Arc::new(InFlightLinks {
                state: Mutex::new(None),
                ready: std::sync::Condvar::new(),
            });
            map.insert(key.clone(), Arc::clone(&created));
            (created, true)
        }
    };
    if !leader {
        let mut guard = slot.state.lock().unwrap_or_else(|e| e.into_inner());
        while guard.is_none() {
            guard = slot.ready.wait(guard).unwrap_or_else(|e| e.into_inner());
        }
        return match guard.as_ref().unwrap() {
            Ok(links) => Ok((**links).clone()),
            Err(message) => Err(anyhow::anyhow!("{message}")),
        };
    }
    struct Guard<'a> {
        inflight: &'a Mutex<InFlightLinkMap>,
        key: (SourceStamp, i32),
        slot: Arc<InFlightLinks>,
        published: bool,
    }
    impl Guard<'_> {
        fn publish(&mut self, result: Result<Arc<Vec<PdfPageLink>>, String>) {
            self.published = true;
            *self.slot.state.lock().unwrap_or_else(|e| e.into_inner()) = Some(result);
            self.slot.ready.notify_all();
        }
    }
    impl Drop for Guard<'_> {
        fn drop(&mut self) {
            {
                let mut map = self.inflight.lock().unwrap_or_else(|e| e.into_inner());
                if map.get(&self.key).is_some_and(|cur| Arc::ptr_eq(cur, &self.slot)) {
                    map.remove(&self.key);
                }
            }
            if !self.published {
                let mut state = self.slot.state.lock().unwrap_or_else(|e| e.into_inner());
                if state.is_none() {
                    *state = Some(Err("PDF link extraction aborted".into()));
                }
                self.slot.ready.notify_all();
            }
        }
    }
    let mut flight_guard = Guard {
        inflight,
        key,
        slot: Arc::clone(&slot),
        published: false,
    };
    if let Some(links) = cache().get_links(&source, page_index) {
        flight_guard.publish(Ok(Arc::clone(&links)));
        return Ok((*links).clone());
    }
    let outcome = (|| -> anyhow::Result<Arc<Vec<PdfPageLink>>> {
        let links = extract()?;
        anyhow::ensure!(
            SourceStamp::read(path).as_ref() == Some(&source),
            "PDF source changed during link extraction"
        );
        let shared = Arc::new(links);
        let wake = cache().insert_links(LinkEntry {
            source: source.clone(),
            page_index,
            links: Arc::clone(&shared),
        });
        if wake {
            super::worker::wake_idle();
        }
        Ok(shared)
    })();
    match outcome {
        Ok(shared) => {
            flight_guard.publish(Ok(Arc::clone(&shared)));
            Ok((*shared).clone())
        }
        Err(err) => {
            flight_guard.publish(Err(err.to_string()));
            Err(err)
        }
    }
}

pub(super) fn idle_wait() -> Option<Duration> {
    cache().idle_wait(Instant::now())
}

#[cfg(test)]
mod tests;
