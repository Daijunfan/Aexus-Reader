//! Bounded long-image planning and row-streamed PNG encoding.
use super::budget::{self, Budget, IO_CHECKPOINT_BYTES, RGB_CHANNELS};
use crate::pdf_engine::{render_pdf_page_png_for_export, PdfExportWork};
use anyhow::Result;
use image::RgbImage;
use lopdf::Document;
use std::fs::File;
use std::io::Write;
use std::path::Path;

mod layout;
mod rows;
#[cfg(test)]
mod tests;

fn encode(
    output: impl Write, plan: &layout::Layout, work: &PdfExportWork,
    mut render: impl FnMut(usize) -> Result<RgbImage>,
) -> Result<()> {
    work.check()?;
    let row_bytes = budget::product("PNG row bytes", u64::from(plan.width), RGB_CHANNELS)?;
    budget::limit("PNG row bytes", row_bytes, IO_CHECKPOINT_BYTES as u64)?;
    let mut encoder = ::png::Encoder::new(output, plan.width, plan.height);
    encoder.set_color(::png::ColorType::Rgb);
    encoder.set_depth(::png::BitDepth::Eight);
    let mut writer = encoder.write_header()?;
    {
        let mut stream = writer.stream_writer()?;
        let mut row = vec![255; usize::try_from(row_bytes)?];
        for (index, size) in plan.pages.iter().copied().enumerate() {
            work.check()?;
            let image = render(index)?;
            work.check()?;
            let sampler = rows::Sampler::new(&image, size, plan.width)?;
            row.fill(255);
            for y in 0..size.height {
                // A row is at most 98,304 bytes under the public width budget.
                work.check()?;
                sampler.write_row(y, &mut row)?;
                stream.write_all(&row)?;
            }
        }
        work.check()?;
        stream.finish()?;
    }
    work.check()?;
    writer.finish()?;
    work.check()
}

pub(super) fn write(
    output: &mut File, pdf: &Path, scale: f64, budget: &Budget, work: &PdfExportWork,
) -> Result<(u32, u32)> {
    work.check()?;
    let plan = {
        let document = Document::load(pdf)?;
        work.check()?;
        layout::build(&document, scale, budget, work)?
    };
    // The Lopdf document is released before raster images and the encoder coexist.
    encode(output, &plan, work, |index| {
        work.check()?;
        // This helper invokes the shared work's raster charge exactly once. Planning
        // above only estimates; do not charge these decoded pixels a second time.
        let tile = render_pdf_page_png_for_export(pdf, i32::try_from(index)?, scale as f32, work)?;
        work.check()?;
        let bytes = aexus_mind::decode_resource(&tile.png_base64)?;
        let image = image::load_from_memory(&bytes)?.into_rgb8();
        work.check()?;
        Ok(image)
    })?;
    Ok((plan.width, plan.height))
}
