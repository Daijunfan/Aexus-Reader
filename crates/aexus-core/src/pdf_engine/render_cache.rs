use super::{target_width, PdfPngTile, PdfTextSpan};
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

type SpanCache = VecDeque<SpanEntry>;

#[derive(Default)]
struct RenderCache {
    entries: VecDeque<Entry>,
    bytes: usize,
    spans: SpanCache,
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
        let mut stamps = self.entries.iter().map(|e| &e.source)
            .chain(self.spans.iter().map(|e| &e.source));
        let Some(old) = stamps.find(|old| old.path == source.path) else { return true };
        if old == source {
            return true;
        }
        if old.modified > source.modified {
            return false;
        }
        self.spans.retain(|e| e.source.path != source.path);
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
            if self.entries.is_empty() && self.spans.is_empty() {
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
        entries: VecDeque::new(), bytes: 0, spans: SpanCache::new(), last_access: None,
    });
    CACHE.lock().unwrap_or_else(|e| e.into_inner())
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

pub(super) fn page_spans(
    path: &Path, page_index: i32, extract: impl FnOnce() -> anyhow::Result<Vec<PdfTextSpan>>,
) -> anyhow::Result<Vec<PdfTextSpan>> {
    let Some(source) = SourceStamp::read(path) else { return extract() };
    let hit = cache().get_spans(&source, page_index);
    if let Some(spans) = hit {
        return Ok((*spans).clone());
    }
    let spans = extract()?;
    anyhow::ensure!(SourceStamp::read(path).as_ref() == Some(&source), "PDF source changed during text extraction");
    let entry = SpanEntry { source, page_index, spans: Arc::new(spans.clone()) };
    let wake = cache().insert_spans(entry);
    if wake {
        super::worker::wake_idle();
    }
    Ok(spans)
}

pub(super) fn idle_wait() -> Option<Duration> {
    cache().idle_wait(Instant::now())
}

#[cfg(test)]
mod tests;
