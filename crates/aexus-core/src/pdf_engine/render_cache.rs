use super::{target_width, PdfRenderedTile};
use std::cell::RefCell;
use std::collections::VecDeque;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::SystemTime;

// Only the PDFium owner thread retains raster results. Native handles never enter this cache.
const MAX_BYTES: usize = 64 * 1024 * 1024;
const MAX_ENTRIES: usize = 64;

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
            identity: windows_identity(&file)?,
            #[cfg(unix)]
            identity: {
                use std::os::unix::fs::MetadataExt;
                (metadata.dev(), metadata.ino(), metadata.ctime(), metadata.ctime_nsec())
            },
        })
    }
}

#[cfg(windows)]
fn windows_identity(file: &std::fs::File) -> Option<(u64, [u8; 16], i64)> {
    use std::os::windows::io::AsRawHandle;
    use windows::Win32::{Foundation::HANDLE, Storage::FileSystem::{
        FileBasicInfo, FileIdInfo, GetFileInformationByHandleEx, FILE_BASIC_INFO, FILE_ID_INFO,
    }};
    let handle = HANDLE(file.as_raw_handle());
    let mut id = FILE_ID_INFO::default();
    let mut basic = FILE_BASIC_INFO::default();
    // Both output buffers live for the calls and have the exact Win32 type for their class.
    unsafe {
        GetFileInformationByHandleEx(handle, FileIdInfo, std::ptr::from_mut(&mut id).cast(),
            std::mem::size_of::<FILE_ID_INFO>() as u32).ok()?;
        GetFileInformationByHandleEx(handle, FileBasicInfo, std::ptr::from_mut(&mut basic).cast(),
            std::mem::size_of::<FILE_BASIC_INFO>() as u32).ok()?;
    }
    Some((id.VolumeSerialNumber, id.FileId.Identifier, basic.ChangeTime))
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
    tile: Arc<PdfRenderedTile>,
}

impl Entry {
    fn bytes(&self) -> usize {
        self.tile.png_base64.capacity()
            .saturating_add(self.source.path.capacity())
            .saturating_add(std::mem::size_of::<Self>() + std::mem::size_of::<PdfRenderedTile>() + 2 * std::mem::size_of::<usize>())
    }
}

struct RenderCache {
    entries: VecDeque<Entry>,
    bytes: usize,
}

impl RenderCache {
    fn remove_old_versions(&mut self, source: &SourceStamp) {
        self.entries.retain(|entry| entry.source.path != source.path || entry.source == *source);
        self.bytes = self.entries.iter().map(Entry::bytes).sum();
    }

    fn get(&mut self, source: &SourceStamp, page_index: i32, scale: f32, style: Style) -> Option<Arc<PdfRenderedTile>> {
        self.remove_old_versions(source);
        let index = self.entries.iter().position(|entry| {
            entry.source == *source
                && entry.tile.page_index == page_index
                && entry.style == style
                && Some(entry.target_width) == target_width(scale, entry.tile.page_width_pt, entry.tile.page_height_pt)
        })?;
        let entry = self.entries.remove(index)?;
        let tile = Arc::clone(&entry.tile);
        self.entries.push_back(entry);
        Some(tile)
    }

    fn insert(&mut self, source: SourceStamp, target_width: i32, style: Style, tile: &Arc<PdfRenderedTile>) {
        let entry = Entry { source, target_width, style, tile: Arc::clone(tile) };
        let bytes = entry.bytes();
        if bytes > MAX_BYTES {
            return;
        }
        self.remove_old_versions(&entry.source);
        while self.bytes.saturating_add(bytes) > MAX_BYTES || self.entries.len() >= MAX_ENTRIES {
            let Some(oldest) = self.entries.pop_front() else { break };
            self.bytes -= oldest.bytes();
        }
        self.bytes += bytes;
        self.entries.push_back(entry);
    }
}

thread_local! {
    static CACHE: RefCell<RenderCache> = const {
        RefCell::new(RenderCache { entries: VecDeque::new(), bytes: 0 })
    };
}

pub(super) fn get(source: &SourceStamp, page_index: i32, scale: f32, style: Style) -> Option<Arc<PdfRenderedTile>> {
    CACHE.with(|cache| cache.borrow_mut().get(source, page_index, scale, style))
}

pub(super) fn insert(source: SourceStamp, target_width: i32, style: Style, tile: &Arc<PdfRenderedTile>) {
    CACHE.with(|cache| cache.borrow_mut().insert(source, target_width, style, tile));
}
