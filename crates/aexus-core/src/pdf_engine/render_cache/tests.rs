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

fn span_entry(source: &SourceStamp, page_index: i32) -> SpanEntry {
    SpanEntry { source: source.clone(), page_index, spans: Arc::new(Vec::new()) }
}

#[test]
fn revisiting_a_page_reuses_its_spans_without_reopening_the_pdf() -> Result<()> {
    let file = tempfile::NamedTempFile::new()?;
    let path = file.path();
    let mut first = page_spans(path, 0, || Ok(vec![PdfTextSpan {
        text: "Chapter".into(), line_bounds: None, writing_direction: None,
        x: 0.1, y: 0.2, width: 0.3, height: 0.4,
    }]))?;
    first[0].text.clear();
    let hit = crate::pdf_engine::extract_pdf_page_spans(path, 0)?;
    assert_eq!(hit[0].text, "Chapter");
    assert_eq!(hit[0].width, 0.3);
    assert!(page_spans(path, 1, || Ok(Vec::new()))?.is_empty());
    assert!(crate::pdf_engine::extract_pdf_page_spans(path, 1)?.is_empty());
    file.close()?;
    Ok(())
}

#[test]
fn changed_sources_invalidate_both_page_caches() -> Result<()> {
    let file = tempfile::NamedTempFile::new()?;
    let original = SourceStamp::read(file.path()).context("missing stamp")?;
    let mut cache = RenderCache::default();
    let tile = entry(&original, 0, false);
    let style = tile.style;
    cache.insert(tile);
    cache.insert_spans(span_entry(&original, 1));
    file.as_file().set_len(1)?;
    let updated = SourceStamp::read(file.path()).context("missing updated stamp")?;
    assert!(cache.get_spans(&updated, 1).is_none());
    cache.insert_spans(span_entry(&updated, 1));
    assert!(cache.get_spans(&original, 1).is_none());
    assert!(cache.get(&original, 0, 1.0, style, true).is_none());
    assert_eq!(cache.bytes, 0);
    file.as_file().set_len(2)?;
    let latest = SourceStamp::read(file.path()).context("missing latest stamp")?;
    cache.insert(entry(&latest, 0, false));
    assert!(cache.get_spans(&updated, 1).is_none());
    Ok(())
}

#[test]
fn text_extraction_rejects_a_source_change_before_publication() -> Result<()> {
    let file = tempfile::NamedTempFile::new()?;
    let result = page_spans(file.path(), 0, || {
        file.as_file().set_len(8)?;
        Ok(Vec::new())
    });
    assert!(result.unwrap_err().to_string().contains("source changed"));
    Ok(())
}

#[test]
fn span_lru_promotes_hits_and_evicts_the_least_recent_page() -> Result<()> {
    let file = tempfile::NamedTempFile::new()?;
    let source = SourceStamp::read(file.path()).context("missing stamp")?;
    let mut cache = RenderCache::default();
    for page in 0..128 {
        cache.insert_spans(span_entry(&source, page));
    }
    let first = cache.get_spans(&source, 0).context("evicted too early")?;
    cache.insert_spans(span_entry(&source, 128));
    assert!(cache.get_spans(&source, 1).is_none());
    assert!(Arc::ptr_eq(&first, &cache.get_spans(&source, 0).unwrap()));
    assert!(cache.get_spans(&source, 128).is_some());
    Ok(())
}

#[test]
fn span_only_idle_trim_and_purge_keep_the_worker_on_schedule() -> Result<()> {
    let file = tempfile::NamedTempFile::new()?;
    let source = SourceStamp::read(file.path()).context("missing stamp")?;
    let mut cache = RenderCache::default();
    assert!(cache.insert_spans(span_entry(&source, 0)));
    for page in 1..=WARM_SPANS {
        cache.insert_spans(span_entry(&source, page as i32));
    }
    let at = cache.last_access.unwrap();
    let tier = Duration::from_secs(30);
    assert_eq!(cache.idle_wait(at), Some(tier));
    assert_eq!(cache.idle_wait(at + tier), Some(tier));
    assert!(cache.get_spans(&source, 0).is_none());
    assert!(cache.get_spans(&source, 1).is_some());
    let last = cache.last_access.unwrap();
    assert_eq!(cache.idle_wait(last + tier * 2), None);
    assert!(cache.get_spans(&source, 1).is_none());
    assert!(cache.insert_spans(span_entry(&source, 0)));
    Ok(())
}

#[test]
fn page_spans_coalesces_concurrent_inflight_extractions() -> Result<()> {
    use std::sync::atomic::{AtomicUsize, Ordering};
    use std::sync::Barrier;

    let file = tempfile::NamedTempFile::new()?;
    std::fs::write(file.path(), b"unique-single-flight-span-test")?;
    let path = file.path().to_path_buf();
    let calls = Arc::new(AtomicUsize::new(0));
    let barrier = Arc::new(Barrier::new(4));

    let handles: Vec<_> = (0..4)
        .map(|_| {
            let p = path.clone();
            let c = Arc::clone(&calls);
            let b = Arc::clone(&barrier);
            std::thread::spawn(move || {
                b.wait();
                page_spans(&p, 0, || {
                    c.fetch_add(1, Ordering::SeqCst);
                    std::thread::sleep(Duration::from_millis(40));
                    Ok(vec![PdfTextSpan {
                        text: "hello".into(),
                        line_bounds: None,
                        writing_direction: None,
                        x: 0.1,
                        y: 0.1,
                        width: 0.2,
                        height: 0.05,
                    }])
                })
            })
        })
        .collect();

    for handle in handles {
        let spans = handle.join().unwrap()?;
        assert_eq!(spans.len(), 1);
        assert_eq!(spans[0].text, "hello");
    }
    assert_eq!(calls.load(Ordering::SeqCst), 1);
    Ok(())
}

#[test]
fn older_mtime_restored_file_evicts_stale_cache_and_caches_links() -> Result<()> {
    let file = tempfile::NamedTempFile::new()?;
    let newer = SourceStamp::read(file.path()).context("missing stamp")?;
    let mut older = newer.clone();
    older.modified = newer
        .modified
        .checked_sub(Duration::from_secs(60))
        .unwrap_or(newer.modified);
    older.length = newer.length.wrapping_add(1);
    let mut cache = RenderCache::default();
    let tile = entry(&newer, 0, false);
    let style = tile.style;
    cache.insert(tile);
    cache.insert_links(LinkEntry {
        source: newer.clone(),
        page_index: 0,
        links: Arc::new(vec![PdfPageLink {
            x: 0.1,
            y: 0.1,
            width: 0.2,
            height: 0.05,
            uri: Some("https://example.com".into()),
            target_page: None,
        }]),
    });
    cache.insert(entry(&older, 0, false));
    assert!(cache.get(&newer, 0, 1.0, style, true).is_none());
    assert!(cache.get_links(&newer, 0).is_none());
    assert!(cache.get(&older, 0, 1.0, style, true).is_some());
    cache.insert_links(LinkEntry {
        source: older.clone(),
        page_index: 0,
        links: Arc::new(Vec::new()),
    });
    assert!(cache.get_links(&older, 0).is_some());
    Ok(())
}
