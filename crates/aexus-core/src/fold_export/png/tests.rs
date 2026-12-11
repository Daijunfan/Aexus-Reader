use super::*;
use crate::fold_export::types::{FoldExportError, FoldExportErrorKind};
use anyhow::Context;
use image::Rgb;
use lopdf::{dictionary, Object};
use std::sync::{atomic::{AtomicBool, AtomicU64, Ordering}, Arc};

fn pdf(sizes: &[(i64, i64)]) -> Result<Document> {
    let mut doc = Document::with_version("1.5");
    let pages = doc.new_object_id();
    let mut children = Vec::new();
    for &(width, height) in sizes {
        let page = doc.add_object(dictionary! {
            "Type" => "Page", "Parent" => pages,
            "MediaBox" => vec![0.into(), 0.into(), width.into(), height.into()],
            "Resources" => dictionary! {}
        });
        children.push(Object::Reference(page));
    }
    doc.objects.insert(pages, dictionary! {
        "Type" => "Pages", "Kids" => children, "Count" => i64::try_from(sizes.len())?
    }.into());
    let catalog = doc.add_object(dictionary! { "Type" => "Catalog", "Pages" => pages });
    doc.trailer.set("Root", catalog);
    Ok(doc)
}

fn limit_error<T>(result: Result<T>) -> Result<()> {
    let error = result.err().context("expected PNG budget rejection")?;
    assert_eq!(error.downcast_ref::<FoldExportError>().context("typed limit")?.kind,
        FoldExportErrorKind::LimitExceeded);
    Ok(())
}

#[test]
fn png_plan_preserves_requested_scale_and_checks_all_budgets_before_encoding() -> Result<()> {
    let charges = Arc::new(AtomicU64::new(0));
    let observed = Arc::clone(&charges);
    let work = PdfExportWork::background(|| Ok(())).with_raster_charge(move |width, height| {
        observed.fetch_add(u64::from(width) * u64::from(height), Ordering::AcqRel);
        Ok(())
    });
    let budget = Budget::default();
    let plan = layout::build(&pdf(&[(1000, 1000)])?, 10.0, &budget, &work)?;
    assert_eq!((plan.width, plan.height), (10_000, 10_000));
    assert_eq!(budget::dimensions(10.0, 1000.0, 1000.0)?, (3500, 3500));
    assert_eq!(charges.load(Ordering::Acquire), 0);
    for sizes in [
        vec![(32_769, 1)], vec![(1, 262_145)],
        vec![(100, 200_000), (100, 200_000)], vec![(1000, 128_000), (1000, 1)],
    ] {
        limit_error(layout::build(&pdf(&sizes)?, 1.0, &budget, &work))?;
    }
    let exhausted = Budget::default();
    exhausted.charge()(16_000, 16_000)?;
    limit_error(layout::build(&pdf(&[(100, 100)])?, 1.0, &exhausted, &work))?;

    let directory = tempfile::tempdir()?;
    let source = directory.path().join("too-wide.pdf");
    pdf(&[(32_769, 1)])?.save(&source)?;
    let mut output = tempfile::tempfile()?;
    limit_error(write(&mut output, &source, 1.0, &budget, &work))?;
    assert_eq!(output.metadata()?.len(), 0);
    assert_eq!(charges.load(Ordering::Acquire), 0);
    Ok(())
}

#[test]
fn png_stream_retains_bilinear_pixels_page_order_and_white_centered_padding() -> Result<()> {
    let plan = layout::Layout {
        width: 6, height: 6,
        pages: vec![
            layout::PageSize { width: 6, height: 1 },
            layout::PageSize { width: 4, height: 4 },
            layout::PageSize { width: 2, height: 1 },
        ],
    };
    let mut blended = RgbImage::new(2, 2);
    for (x, y, value) in [(0, 0, 0), (1, 0, 100), (0, 1, 200), (1, 1, 255)] {
        blended.put_pixel(x, y, Rgb([value; 3]));
    }
    let mut bytes = Vec::new();
    let mut visited = Vec::new();
    encode(&mut bytes, &plan, &PdfExportWork::default(), |index| {
        visited.push(index);
        Ok(match index {
            0 => RgbImage::from_pixel(6, 1, Rgb([10, 20, 30])),
            1 => blended.clone(),
            _ => RgbImage::from_pixel(2, 1, Rgb([90, 100, 110])),
        })
    })?;
    let image = image::load_from_memory(&bytes)?.into_rgb8();
    assert_eq!(visited, [0, 1, 2]);
    assert_eq!(image.dimensions(), (6, 6));
    assert_eq!(image.get_pixel(0, 0).0, [10, 20, 30]);
    assert_eq!(image.get_pixel(2, 2).0, [72, 72, 72]);
    for (x, y) in [(0, 1), (5, 4), (0, 5), (1, 5), (4, 5), (5, 5)] {
        assert_eq!(image.get_pixel(x, y).0, [255; 3]);
    }
    assert_eq!(image.get_pixel(2, 5).0, [90, 100, 110]);
    assert_eq!(image.get_pixel(3, 5).0, [90, 100, 110]);
    Ok(())
}

#[test]
fn png_cancellation_precedes_source_io_and_stops_between_streamed_pages() -> Result<()> {
    let work = PdfExportWork::background(|| Err(FoldExportError::cancelled().into()));
    let mut output = tempfile::tempfile()?;
    let error = write(&mut output, Path::new("not-opened.pdf"), 2.0, &Budget::default(), &work)
        .err().context("expected cancellation")?;
    assert_eq!(error.downcast_ref::<FoldExportError>().context("typed cancellation")?.kind,
        FoldExportErrorKind::Cancelled);
    assert_eq!(output.metadata()?.len(), 0);

    let cancelled = Arc::new(AtomicBool::new(false));
    let observed = Arc::clone(&cancelled);
    let work = PdfExportWork::background(move || {
        if observed.load(Ordering::Acquire) { Err(FoldExportError::cancelled().into()) } else { Ok(()) }
    });
    let plan = layout::Layout {
        width: 2, height: 2, pages: vec![layout::PageSize { width: 2, height: 1 }; 2],
    };
    let mut calls = 0;
    let mut bytes = Vec::new();
    let error = encode(&mut bytes, &plan, &work, |_| {
        calls += 1;
        cancelled.store(true, Ordering::Release);
        Ok(RgbImage::from_pixel(2, 1, Rgb([0; 3])))
    }).err().context("expected streamed cancellation")?;
    assert_eq!(error.downcast_ref::<FoldExportError>().context("typed streamed cancellation")?.kind,
        FoldExportErrorKind::Cancelled);
    assert_eq!(calls, 1);
    Ok(())
}
