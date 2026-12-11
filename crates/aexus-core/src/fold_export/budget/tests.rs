use super::*;
use crate::fold_export::{fixtures, plan};
use crate::pdf_engine::PdfExportWork;

#[test]
fn planning_does_not_charge_actual_work_or_retained_pixels() -> Result<()> {
    let mut pages = plan::build(&fixtures::pdf(100, 200, 1), &[], false, &PdfExportWork::default())?;
    pages[0].bands = vec![(0., 100.)];
    pages[0].height = 100.;
    let mut budget = Budget::default();
    budget.charge()(10, 20)?;
    budget.reserve_crops(&pages, 2., &PdfExportWork::default())?;
    assert_eq!(budget.raster_pixels.load(Ordering::Acquire), 200);
    assert_eq!(budget.retained_rgb_bytes, 0);
    assert_eq!(budget.reserve_rgb(201, 100)?, 60_300);
    assert_eq!(budget.retained_rgb_bytes, 60_300);
    assert_eq!(budget.raster_pixels.load(Ordering::Acquire), 200);
    Ok(())
}

#[test]
fn shared_raster_and_retained_rgb_limits_reject_before_allocation() -> Result<()> {
    let mut budget = Budget::default();
    let work = PdfExportWork::default().with_raster_charge(budget.charge());
    work.charge_raster(16_000, 16_000)?;
    let error = work.clone().charge_raster(1, 1).expect_err("shared limit");
    assert_eq!(FoldExportError::from_anyhow(error).kind, FoldExportErrorKind::LimitExceeded);
    assert_eq!(budget.raster_pixels.load(Ordering::Acquire), MAX_RASTER_PIXELS);
    let rows = MAX_RETAINED_RGB_BYTES / RGB_CHANNELS;
    budget.reserve_rgb(1, rows)?;
    let retained = budget.retained_rgb_bytes;
    let error = budget.reserve_rgb(1, 1).expect_err("retained limit");
    assert_eq!(FoldExportError::from_anyhow(error).kind, FoldExportErrorKind::LimitExceeded);
    assert_eq!(budget.retained_rgb_bytes, retained);
    assert!(product("overflow", u64::MAX, 2).is_err());
    Ok(())
}
