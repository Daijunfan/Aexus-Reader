use super::*;
use crate::fold_export::fixtures;
use crate::models::PdfReadingFoldBand;

fn fold(bands: Vec<(i32, f64, f64)>) -> PdfReadingFold {
    PdfReadingFold {
        id: uuid::Uuid::new_v4().to_string(), title: "section".into(),
        chapter_id: None, collapsed: false,
        bands: bands.into_iter().map(|(page_index, from, to)| PdfReadingFoldBand { page_index, from, to }).collect(),
    }
}

#[test]
fn selected_union_and_visible_complement_use_saved_bands_not_collapsed() -> Result<()> {
    let source = fixtures::pdf(100, 200, 2);
    let folds = vec![fold(vec![(0, 0.2, 0.5), (0, 0.4, 0.7), (1, 0.0, 1.0)])];
    let work = PdfExportWork::default();
    let selected = build(&source, &folds, true, &work)?;
    assert_eq!(selected.len(), 2);
    assert_eq!(selected[0].bands, vec![(40., 140.)]);
    assert_eq!(selected[1].height, 200.);
    let visible = build(&source, &folds, false, &work)?;
    assert_eq!(visible.len(), 1);
    assert_eq!(visible[0].bands, vec![(0., 40.), (140., 200.)]);
    assert_eq!(visible[0].pixel_bands(100)?, vec![(0, 20), (70, 100)]);
    let unmodified = build(&source, &[], false, &work)?;
    assert_eq!(unmodified.len(), 2);
    assert!(!unmodified[0].needs_raster());
    Ok(())
}

#[test]
fn stale_or_invalid_bands_fail_before_any_raster() {
    let source = fixtures::pdf(100, 200, 1);
    for bands in [
        vec![(1, 0., 0.5)], vec![(-1, 0., 0.5)], vec![(0, f64::NAN, 0.5)],
        vec![(0, 0.5, 0.5)], vec![(0, 0., 1.1)],
    ] {
        let error = build(&source, &[fold(bands)], false, &PdfExportWork::default()).err().expect("invalid bands");
        assert_eq!(super::super::FoldExportError::from_anyhow(error).kind, FoldExportErrorKind::Conflict);
    }
    let error = build(&source, &[fold(vec![(0, 0., 1.)])], false, &PdfExportWork::default()).err().expect("all removed");
    assert_eq!(error.to_string(), "No source region remains for export");
}
