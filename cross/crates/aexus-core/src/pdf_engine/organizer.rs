use super::{display_transform, geometry_config, mapped_bounds, native_media_box, with_pdf_page};
use crate::models::CodableRect;
use anyhow::{ensure, Result};
use std::path::Path;

/// Resolve all lines of one selection against the same logical page. PDFium
/// owns rotation and CropBox translation; the destination uses MediaBox units.
pub(crate) fn organizer_media_rects(
    path: &Path, index: i32, rects: &[CodableRect],
) -> Result<Vec<CodableRect>> {
    if rects.is_empty() { return Ok(Vec::new()); }
    let rects = rects.to_vec();
    with_pdf_page(path, index, move |page, path| {
        let [x0, y0, x1, y1] = native_media_box(page, path, index)?;
        let (w, h, config) = geometry_config(page);
        let [a, b, c, d, e, f] = display_transform(page, &config, w, h)?;
        let mut result = Vec::with_capacity(rects.len());
        for rect in rects {
            let [left, bottom, right, top] = mapped_bounds(
                rect.x, rect.y, rect.width, rect.height, |x, y| {
                    ensure!(x.is_finite() && y.is_finite(), "无效的 PDF 选区坐标");
                    let (x, y) = if rect.is_normalized {
                        let (u, v) = (x.clamp(0., 1.), y.clamp(0., 1.));
                        (a * u + c * v + e, b * u + d * v + f)
                    } else {
                        (x, y)
                    };
                    Ok((((x - x0) / (x1 - x0)).clamp(0., 1.), ((y - y0) / (y1 - y0)).clamp(0., 1.)))
                },
            )?;
            if right > left && top > bottom {
                result.push(CodableRect {
                    x: left, y: bottom, width: right - left, height: top - bottom, is_normalized: true,
                });
            }
        }
        Ok(result)
    })
}
