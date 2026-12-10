use super::layout::PageSize;
use super::super::budget::{product, RGB_CHANNELS};
use anyhow::{ensure, Context, Result};
use image::RgbImage;

pub(super) struct Sampler<'a> {
    image: &'a RgbImage,
    size: PageSize,
    start: usize,
    row_bytes: usize,
    horizontal: Vec<(u32, u32, f64)>,
}

impl<'a> Sampler<'a> {
    pub(super) fn new(image: &'a RgbImage, size: PageSize, canvas_width: u32) -> Result<Self> {
        ensure!(image.width() > 0 && image.height() > 0 && size.width > 0 && size.height > 0,
            "Empty folded raster");
        ensure!(canvas_width >= size.width, "Folded raster exceeds PNG width");
        let row_bytes = usize::try_from(product("PNG page row bytes", u64::from(size.width), RGB_CHANNELS)?)?;
        let start = usize::try_from(product("PNG left padding",
            u64::from((canvas_width - size.width) / 2), RGB_CHANNELS)?)?;
        let horizontal = if size.width == image.width() && size.height == image.height() {
            Vec::new()
        } else {
            (0..size.width).map(|x| {
                let source = ((f64::from(x) + 0.5) * f64::from(image.width())
                    / f64::from(size.width) - 0.5).clamp(0.0, f64::from(image.width() - 1));
                (source.floor() as u32, source.ceil() as u32, source.fract())
            }).collect()
        };
        Ok(Self { image, size, start, row_bytes, horizontal })
    }

    pub(super) fn write_row(&self, y: u32, row: &mut [u8]) -> Result<()> {
        ensure!(y < self.size.height, "Folded PNG row outside page");
        let end = self.start.checked_add(self.row_bytes).context("PNG row range overflow")?;
        let target = row.get_mut(self.start..end).context("PNG row buffer too small")?;
        if self.size.width == self.image.width() && self.size.height == self.image.height() {
            let offset = usize::try_from(y)?.checked_mul(self.row_bytes).context("PNG source row overflow")?;
            let end = offset.checked_add(self.row_bytes).context("PNG source range overflow")?;
            target.copy_from_slice(self.image.as_raw().get(offset..end).context("PNG source row missing")?);
            return Ok(());
        }
        let source_y = ((f64::from(y) + 0.5) * f64::from(self.image.height())
            / f64::from(self.size.height) - 0.5).clamp(0.0, f64::from(self.image.height() - 1));
        let (y0, y1, fraction_y) = (source_y.floor() as u32, source_y.ceil() as u32, source_y.fract());
        for (x, &(x0, x1, fraction_x)) in self.horizontal.iter().enumerate() {
            let (a, b, c, d) = (
                self.image.get_pixel(x0, y0), self.image.get_pixel(x1, y0),
                self.image.get_pixel(x0, y1), self.image.get_pixel(x1, y1),
            );
            for channel in 0..RGB_CHANNELS as usize {
                let upper = (1.0 - fraction_x) * f64::from(a[channel]) + fraction_x * f64::from(b[channel]);
                let lower = (1.0 - fraction_x) * f64::from(c[channel]) + fraction_x * f64::from(d[channel]);
                target[x * RGB_CHANNELS as usize + channel] =
                    ((1.0 - fraction_y) * upper + fraction_y * lower).round() as u8;
            }
        }
        Ok(())
    }
}
