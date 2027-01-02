//! Cooperative checkpoints for export-owned PDF work. Native calls remain synchronous.
use super::{worker, Pdfium};
use anyhow::{Context, Result};
use std::io::{Read, Write};
use std::sync::{atomic::AtomicBool, Arc};

type Checkpoint = Arc<dyn Fn() -> Result<()> + Send + Sync>;
type RasterCharge = Arc<dyn Fn(u32, u32) -> Result<()> + Send + Sync>;

/// Default work preserves the existing foreground, non-cancellable entry points.
#[derive(Clone, Default)]
pub(crate) struct PdfExportWork {
    background: bool,
    checkpoint: Option<Checkpoint>,
    raster_charge: Option<RasterCharge>,
}

impl PdfExportWork {
    pub(crate) const IO_CHECKPOINT_BYTES: usize = 1024 * 1024;

    pub(crate) fn background(checkpoint: impl Fn() -> Result<()> + Send + Sync + 'static) -> Self {
        Self { background: true, checkpoint: Some(Arc::new(checkpoint)), raster_charge: None }
    }

    pub(crate) fn with_raster_charge(
        mut self, charge: impl Fn(u32, u32) -> Result<()> + Send + Sync + 'static,
    ) -> Self {
        self.raster_charge = Some(Arc::new(charge));
        self
    }

    /// Charge each consumed raster once, including cached tiles, before bitmap allocation.
    pub(crate) fn charge_raster(&self, width: u32, height: u32) -> Result<()> {
        self.check()?;
        self.raster_charge.as_ref().map_or(Ok(()), |charge| charge(width, height))
    }

    pub(crate) fn check(&self) -> Result<()> {
        self.checkpoint.as_ref().map_or(Ok(()), |check| check())
    }

    /// Check between bounded read/write batches; a single OS I/O call remains synchronous.
    pub(crate) fn copy(&self, input: &mut impl Read, output: &mut impl Write) -> Result<u64> {
        self.check()?;
        let mut buffer = vec![0; Self::IO_CHECKPOINT_BYTES];
        let mut written = 0_u64;
        loop {
            self.check()?;
            let count = match input.read(&mut buffer) {
                Ok(count) => count,
                Err(error) if error.kind() == std::io::ErrorKind::Interrupted => continue,
                Err(error) => return Err(error.into()),
            };
            if count == 0 { break; }
            output.write_all(&buffer[..count])?;
            written = written.checked_add(u64::try_from(count)?).context("Export byte count overflow")?;
        }
        self.check()?;
        Ok(written)
    }

    fn foreground(&self) -> worker::Foreground {
        Arc::new(AtomicBool::new(!self.background))
    }

    /// Queue priority applies before execution. A running native call or queue
    /// wait is not interrupted; checks retain the caller's typed error chain.
    pub(super) fn with_pdfium<T: Send + 'static>(
        &self,
        run: impl FnOnce(&Pdfium, &Self) -> Result<T> + Send + 'static,
    ) -> Result<T> {
        self.check()?;
        let work = self.clone();
        let result = worker::with_priority(self.foreground(), move |engine| {
            work.check()?;
            let result = run(engine, &work);
            work.check()?;
            result
        });
        self.check()?;
        result
    }

    pub(super) fn with_worker<T: Send + 'static>(
        &self,
        run: impl FnOnce(&mut worker::PdfWorker<'_>, &Self) -> Result<T> + Send + 'static,
    ) -> Result<T> {
        self.check()?;
        let work = self.clone();
        let result = worker::with_worker_priority(self.foreground(), move |pdf_worker| {
            work.check()?;
            let result = run(pdf_worker, &work);
            work.check()?;
            result
        });
        self.check()?;
        result
    }
}

#[cfg(test)]
mod copy_tests;

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::atomic::{AtomicU64, Ordering};

    #[derive(Debug)]
    struct Cancelled;
    impl std::fmt::Display for Cancelled {
        fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
            formatter.write_str("cancelled test work")
        }
    }
    impl std::error::Error for Cancelled {}

    #[test]
    fn default_work_keeps_foreground_and_noop_checkpoint() -> Result<()> {
        let work = PdfExportWork::default();
        assert!(work.foreground().load(Ordering::Acquire));
        work.check()
    }

    #[test]
    fn cancelled_export_stops_before_source_resolution_or_native_render() -> Result<()> {
        let db = crate::AexusDatabase::open_in_memory()?;
        let work = PdfExportWork::background(|| Err(Cancelled.into()));
        let path = std::path::Path::new("unused-cancelled-export.pdf");
        let error = super::super::export_document_pdf_with_work(
            &db, Some("missing-document"), None, path,
            &super::super::PdfExportOptions::default(), &work,
        ).expect_err("cancelled before document lookup");
        assert!(error.is::<Cancelled>());
        let error = super::super::render_pdf_page_png_for_export(path, 0, 2.0, &work)
            .expect_err("cancelled before worker admission");
        assert!(error.is::<Cancelled>());
        Ok(())
    }

    #[test]
    fn raster_charge_is_shared_and_cancelled_work_does_not_spend_budget() -> Result<()> {
        let pixels = Arc::new(AtomicU64::new(0));
        let charged = Arc::clone(&pixels);
        let work = PdfExportWork::background(|| Ok(())).with_raster_charge(move |width, height| {
            charged.fetch_add(u64::from(width) * u64::from(height), Ordering::AcqRel);
            Ok(())
        });
        work.charge_raster(10, 20)?;
        work.clone().charge_raster(5, 6)?;
        assert_eq!(pixels.load(Ordering::Acquire), 230);
        let cancelled = PdfExportWork::background(|| Err(Cancelled.into()))
            .with_raster_charge(|_, _| panic!("cancelled work must not spend raster budget"));
        assert!(cancelled.charge_raster(10, 20).expect_err("cancelled").is::<Cancelled>());
        Ok(())
    }

    #[test]
    fn background_clone_preserves_typed_checkpoint_failure() {
        let work = PdfExportWork::background(|| Err(Cancelled.into()));
        assert!(!work.foreground().load(Ordering::Acquire));
        let error = work.clone().check().expect_err("cancelled checkpoint");
        assert!(error.is::<Cancelled>());
    }
}
