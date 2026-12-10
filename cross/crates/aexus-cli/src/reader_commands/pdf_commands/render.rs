//! Page rendering, cropping and encoded image publication.
use super::{geometry::{stored_rect, viewport}, ink::overlay, page_source::ReaderPage};
use aexus_core::{exporters::write_export, models::{CodableRect, StudySet, ThemePreset}};
use anyhow::{ensure, Result};
use image::{ImageEncoder, RgbaImage};
use std::{fs, path::Path};

pub(super) fn save_png(image: &RgbaImage, path: &Path) -> Result<u64> {
    write_export(path, |file| encode_png(image, file))
}

pub(super) fn encode_png(image: &RgbaImage, file: &fs::File) -> Result<()> {
    image::codecs::png::PngEncoder::new(file).write_image(
        image.as_raw(), image.width(), image.height(), image::ExtendedColorType::Rgba8,
    )?;
    Ok(())
}

#[derive(Clone, Copy)]
pub(super) enum Crop {
    Native(CodableRect),
    Stored(CodableRect),
}
pub(super) struct Rendered {
    pub(super) image: RgbaImage,
    pub(super) rect: Option<CodableRect>,
    pub(super) excerpts: usize,
    pub(super) annotations: usize,
}
pub(super) fn render(
    reader: &ReaderPage,
    page: i32,
    scale: f64,
    theme: ThemePreset,
    crop: Option<Crop>,
    annotations: bool,
    scope: Option<&StudySet>,
) -> Result<Rendered> {
    ensure!(
        scale.is_finite() && scale > 0.,
        "Scale must be finite and positive"
    );
    let (mut img, w, h) = reader.image(page, scale.clamp(0.5, 4.), theme)?;
    let counts = if annotations {
        overlay(reader, page, scope, theme, &mut img, w, h)?
    } else {
        (0, 0)
    };
    let rect = crop
        .map(|c| match c {
            Crop::Native(r) => viewport(reader, page, r, w, h),
            Crop::Stored(r) => stored_rect(reader, page, r, w, h),
        })
        .transpose()?;
    if let Some(r) = rect {
        let (pw, ph) = img.dimensions();
        let (pwf, phf) = (f64::from(pw), f64::from(ph));
        let x = (r.x * pwf).floor().clamp(0., pwf) as u32;
        let y = (r.y * phf).floor().clamp(0., phf) as u32;
        let right = ((r.x + r.width) * pwf).ceil().clamp(0., pwf) as u32;
        let bottom = ((r.y + r.height) * phf).ceil().clamp(0., phf) as u32;
        ensure!(right > x && bottom > y, "Crop does not intersect the image");
        img = image::imageops::crop_imm(&img, x, y, right - x, bottom - y).to_image();
    }
    Ok(Rendered {
        image: img,
        rect,
        excerpts: counts.0,
        annotations: counts.1,
    })
}
