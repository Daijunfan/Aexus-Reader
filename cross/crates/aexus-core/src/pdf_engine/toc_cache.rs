//! A bounded cache of owned source trees; no PDFium handles leave its owner thread.

use super::render_cache::SourceStamp;
use crate::models::TocItem;
use anyhow::Result;
use std::collections::VecDeque;
use std::path::Path;
use std::sync::Mutex;

const MAX_BYTES: usize = 8 * 1024 * 1024;
const MAX_ENTRIES: usize = 32;

struct Entry {
    stamp: SourceStamp,
    items: Vec<TocItem>,
    bytes: usize,
}

struct Cache {
    entries: VecDeque<Entry>,
    bytes: usize,
}

static CACHE: Mutex<Cache> = Mutex::new(Cache { entries: VecDeque::new(), bytes: 0 });

fn tree_bytes(items: &[TocItem]) -> usize {
    items.iter().fold(std::mem::size_of_val(items), |bytes, item| {
        bytes.saturating_add(item.id.capacity()).saturating_add(item.title.capacity())
            .saturating_add(tree_bytes(&item.children))
    })
}

pub(super) fn get(stamp: Option<&SourceStamp>) -> Option<Vec<TocItem>> {
    let stamp = stamp?;
    let mut cache = CACHE.lock().unwrap_or_else(|error| error.into_inner());
    let index = cache.entries.iter().position(|entry| entry.stamp == *stamp)?;
    let entry = cache.entries.remove(index)?;
    let items = entry.items.clone();
    cache.entries.push_back(entry);
    Some(items)
}

pub(super) fn remember(path: &Path, stamp: Option<SourceStamp>, items: &[TocItem]) -> Result<()> {
    let Some(stamp) = stamp else { return Ok(()) };
    anyhow::ensure!(SourceStamp::read(path).as_ref() == Some(&stamp),
        "PDF source changed while reading its outline");
    let bytes = tree_bytes(items).saturating_add(std::mem::size_of::<Entry>())
        .saturating_add(path.as_os_str().len());
    if bytes > MAX_BYTES {
        return Ok(());
    }
    let mut cache = CACHE.lock().unwrap_or_else(|error| error.into_inner());
    if let Some(index) = cache.entries.iter().position(|entry| entry.stamp == stamp) {
        if let Some(previous) = cache.entries.remove(index) {
            cache.bytes = cache.bytes.saturating_sub(previous.bytes);
        }
    }
    while cache.entries.len() >= MAX_ENTRIES || cache.bytes.saturating_add(bytes) > MAX_BYTES {
        let Some(previous) = cache.entries.pop_front() else { break };
        cache.bytes = cache.bytes.saturating_sub(previous.bytes);
    }
    cache.bytes += bytes;
    cache.entries.push_back(Entry { stamp, items: items.to_vec(), bytes });
    Ok(())
}
