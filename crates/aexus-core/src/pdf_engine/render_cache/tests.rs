use super::*;
use anyhow::{Context, Result};

fn entry(source: &SourceStamp, index: i32, speculative: bool) -> Entry {
    Entry {
        source: source.clone(),
        target_width: 600,
        style: Style::new(false, None, false),
        tile: Arc::new(PdfPngTile {
            page_index: index, width_px: 600, height_px: 800,
            page_width_pt: 600.0, page_height_pt: 800.0,
            display_to_page: Some([600.0, 0.0, 0.0, -800.0, 0.0, 800.0]),
            png: vec![1, 2, 3],
        }),
        speculative,
    }
}

#[test]
fn shared_raster_preserves_legacy_metadata_and_invalidates_versions() -> Result<()> {
    let file = tempfile::NamedTempFile::new()?;
    let mut source = SourceStamp::read(file.path()).context("missing stamp")?;
    let mut cache = RenderCache::default();
    let seed = entry(&source, 1, true);
    let style = seed.style;
    let png = Arc::clone(&seed.tile);
    cache.insert(seed);
    let hit = cache.get(&source, 1, 1.0001, style, true).context("missing hit")?;
    assert!(Arc::ptr_eq(&png, &hit));
    let old = hit.as_legacy_tile();
    assert_eq!(old.png_base64, "AQID");
    assert_eq!(old.display_to_page, png.display_to_page);
    assert!(cache.get(&source, 1, 1.1, style, true).is_none());
    assert!(cache.get(&source, 1, 1.0, Style::new(true, None, true), true).is_none());
    let previous = source.clone();
    source.length += 1;
    assert!(cache.get(&source, 1, 1.0, style, true).is_none());
    cache.insert(entry(&source, 1, false));
    assert!(cache.get(&previous, 1, 1.0, style, true).is_none());
    assert_eq!(cache.entries.len(), 1);
    assert!(cache.get(&source, 1, 1.0, style, true).is_some());
    Ok(())
}

#[test]
fn idle_trim_keeps_the_most_recent_raster_until_purge() -> Result<()> {
    let file = tempfile::NamedTempFile::new()?;
    let source = SourceStamp::read(file.path()).context("missing stamp")?;
    let mut cache = RenderCache::default();
    for i in 0..2 {
        let mut raster = entry(&source, i, false);
        Arc::get_mut(&mut raster.tile).unwrap().png = Vec::with_capacity(9 * 1024 * 1024);
        cache.insert(raster);
    }
    let at = cache.last_access.unwrap();
    assert_eq!(cache.idle_wait(at), Some(Duration::from_secs(30)));
    assert_eq!(cache.idle_wait(at + Duration::from_secs(30)), Some(Duration::from_secs(30)));
    assert_eq!(cache.entries.len(), 1);
    assert_eq!(cache.entries[0].tile.page_index, 1);
    assert!(cache.bytes <= 16 * 1024 * 1024);
    Ok(())
}

#[test]
fn promoted_prefetch_survives_speculative_churn_until_idle_purge() -> Result<()> {
    let file = tempfile::NamedTempFile::new()?;
    let source = SourceStamp::read(file.path()).context("missing stamp")?;
    let mut cache = RenderCache::default();
    let style = Style::new(false, None, true);
    cache.insert(entry(&source, 0, true));
    assert!(cache.get(&source, 0, 1.0, style, true).is_some());
    for i in 1..=MAX_ENTRIES {
        cache.insert(entry(&source, i as i32, true));
    }
    assert_eq!(cache.entries.len(), MAX_ENTRIES);
    assert_eq!(cache.bytes, cache.entries.iter().map(Entry::bytes).sum::<usize>());
    assert!(cache.get(&source, 1, 1.0, style, true).is_none());
    assert!(cache.get(&source, 0, 1.0, style, true).is_some());
    let at = cache.last_access.unwrap();
    assert_eq!(cache.idle_wait(at + Duration::from_secs(30)), Some(Duration::from_secs(30)));
    assert_eq!(cache.idle_wait(at + Duration::from_secs(60)), None);
    assert_eq!(cache.bytes, 0);
    assert!(cache.entries.is_empty());
    Ok(())
}
