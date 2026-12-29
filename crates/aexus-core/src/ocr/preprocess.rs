use crate::models::CodableRect;
use image::{imageops::FilterType, DynamicImage, GenericImageView, ImageBuffer, Rgba};
use std::path::Path;

const PAGE_OCR_SCALE: f32 = 3.0;
const SMALL_REGION_OCR_SCALE: f32 = 3.5;
#[cfg(target_os = "windows")]
const MAX_OCR_IMAGE_SIDE: u32 = 2600;
#[cfg(not(target_os = "windows"))]
const MAX_OCR_IMAGE_SIDE: u32 = 4096;
const QUIET_BORDER_PX: u32 = 14;
const MAX_REGION_CONTENT_SIDE: u32 = MAX_OCR_IMAGE_SIDE - QUIET_BORDER_PX * 2;

pub fn adaptive_page_ocr_scale() -> f32 {
    PAGE_OCR_SCALE
}

pub fn adaptive_region_ocr_scale(rect: &CodableRect) -> f32 {
    if rect.width < 0.35 || rect.height < 0.25 {
        SMALL_REGION_OCR_SCALE
    } else {
        PAGE_OCR_SCALE
    }
}

pub fn prepare_page_image_for_ocr(image: DynamicImage) -> DynamicImage {
    let (w, h) = image.dimensions();
    if w <= MAX_OCR_IMAGE_SIDE && h <= MAX_OCR_IMAGE_SIDE {
        return image;
    }
    image.resize(MAX_OCR_IMAGE_SIDE, MAX_OCR_IMAGE_SIDE, FilterType::Lanczos3)
}

pub fn save_ocr_png_fast(image: &DynamicImage, out_path: &Path) -> anyhow::Result<()> {
    use image::codecs::png::{CompressionType, FilterType as PngFilterType, PngEncoder};
    use image::ImageEncoder;
    use std::fs::File;
    use std::io::BufWriter;

    let owned;
    let rgba = match image.as_rgba8() {
        Some(buf) => buf,
        None => {
            owned = image.to_rgba8();
            &owned
        }
    };
    let (width, height) = rgba.dimensions();
    let encoder = PngEncoder::new_with_quality(
        BufWriter::new(File::create(out_path)?),
        CompressionType::Fast,
        PngFilterType::Sub,
    );
    encoder.write_image(
        rgba.as_raw(),
        width,
        height,
        image::ExtendedColorType::Rgba8,
    )?;
    Ok(())
}

pub fn prepare_region_image(mut crop: DynamicImage) -> DynamicImage {
    let (w, h) = crop.dimensions();
    if w > 0 && h > 0 && (w < 320 || h < 96) {
        let target_w = w.saturating_mul(2).min(MAX_REGION_CONTENT_SIDE);
        let target_h = h.saturating_mul(2).min(MAX_REGION_CONTENT_SIDE);
        crop = crop.resize(target_w, target_h, FilterType::Lanczos3);
    } else if w > MAX_REGION_CONTENT_SIDE || h > MAX_REGION_CONTENT_SIDE {
        crop = crop.resize(
            MAX_REGION_CONTENT_SIDE,
            MAX_REGION_CONTENT_SIDE,
            FilterType::Lanczos3,
        );
    }

    let mut rgba = crop.to_rgba8();
    apply_mild_contrast_stretch(&mut rgba);
    pad_white_quiet_border(&rgba, QUIET_BORDER_PX)
}

fn apply_mild_contrast_stretch(rgba: &mut ImageBuffer<Rgba<u8>, Vec<u8>>) {
    let mut hist = [0u64; 256];
    let total = u64::from(rgba.width()) * u64::from(rgba.height());
    if total == 0 {
        return;
    }
    for px in rgba.pixels() {
        let luma = ((u32::from(px[0]) * 77 + u32::from(px[1]) * 150 + u32::from(px[2]) * 29) >> 8)
            as usize;
        hist[luma.min(255)] += 1;
    }
    let low_target = total / 50;
    let high_target = total.saturating_sub(total / 50);
    let mut acc = 0u64;
    let mut low = 0u8;
    let mut high = 255u8;
    for (idx, &count) in hist.iter().enumerate() {
        acc += count;
        if acc >= low_target {
            low = idx as u8;
            break;
        }
    }
    acc = 0;
    for (idx, &count) in hist.iter().enumerate() {
        acc += count;
        if acc >= high_target {
            high = idx as u8;
            break;
        }
    }
    let span = high.saturating_sub(low);
    if span <= 8 || span >= 140 {
        return;
    }
    let scale = 236.0 / f64::from(span);
    for px in rgba.pixels_mut() {
        for ch in 0..3 {
            let v = ((f64::from(px[ch]) - f64::from(low)) * scale + 12.0).clamp(0.0, 255.0);
            px[ch] = v.round() as u8;
        }
    }
}

fn pad_white_quiet_border(src: &ImageBuffer<Rgba<u8>, Vec<u8>>, pad: u32) -> DynamicImage {
    let (w, h) = src.dimensions();
    let out_w = w.saturating_add(pad.saturating_mul(2)).min(MAX_OCR_IMAGE_SIDE);
    let out_h = h.saturating_add(pad.saturating_mul(2)).min(MAX_OCR_IMAGE_SIDE);
    let mut canvas = ImageBuffer::from_pixel(out_w, out_h, Rgba([255, 255, 255, 255]));
    let copy_w = w.min(out_w.saturating_sub(pad));
    let copy_h = h.min(out_h.saturating_sub(pad));
    for y in 0..copy_h {
        for x in 0..copy_w {
            canvas.put_pixel(x + pad, y + pad, *src.get_pixel(x, y));
        }
    }
    DynamicImage::ImageRgba8(canvas)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn adaptive_scale_boosts_small_regions() {
        let small = CodableRect {
            x: 0.1,
            y: 0.1,
            width: 0.25,
            height: 0.12,
            is_normalized: true,
        };
        let large = CodableRect {
            x: 0.05,
            y: 0.05,
            width: 0.85,
            height: 0.70,
            is_normalized: true,
        };
        assert_eq!(adaptive_region_ocr_scale(&small), 3.5);
        assert_eq!(adaptive_region_ocr_scale(&large), 3.0);
        assert_eq!(adaptive_page_ocr_scale(), 3.0);
    }

    #[test]
    fn prepare_region_image_upscales_tiny_crops_stretches_contrast_and_adds_quiet_border() {
        let mut buf = ImageBuffer::from_pixel(100, 40, Rgba([180, 180, 180, 255]));
        for y in 10..30 {
            for x in 20..80 {
                buf.put_pixel(x, y, Rgba([120, 120, 120, 255]));
            }
        }
        let prepared = prepare_region_image(DynamicImage::ImageRgba8(buf));
        assert_eq!(prepared.dimensions(), (200 + 28, 80 + 28));
        let rgba = prepared.to_rgba8();
        assert_eq!(*rgba.get_pixel(0, 0), Rgba([255, 255, 255, 255]));
        let ink = rgba.get_pixel(114, 54)[0];
        let paper = rgba.get_pixel(20, 20)[0];
        assert!(paper.saturating_sub(ink) > 150);
    }

    #[test]
    fn prepare_region_image_preserves_aspect_ratio_and_quiet_border_on_wide_single_line_crops() {
        let wide_w = (MAX_REGION_CONTENT_SIDE / 2) + 400;
        let buf = ImageBuffer::from_pixel(wide_w, 60, Rgba([20, 20, 20, 255]));
        let prepared = prepare_region_image(DynamicImage::ImageRgba8(buf));
        let (out_w, out_h) = prepared.dimensions();
        assert!(out_w <= MAX_OCR_IMAGE_SIDE && out_h <= MAX_OCR_IMAGE_SIDE);
        let content_w = f64::from(out_w - QUIET_BORDER_PX * 2);
        let content_h = f64::from(out_h - QUIET_BORDER_PX * 2);
        let expected_ratio = f64::from(wide_w) / 60.0;
        let actual_ratio = content_w / content_h;
        assert!((actual_ratio - expected_ratio).abs() < 1.0);
        let rgba = prepared.to_rgba8();
        assert_eq!(*rgba.get_pixel(0, 0), Rgba([255, 255, 255, 255]));
        assert_eq!(
            *rgba.get_pixel(out_w - 1, out_h - 1),
            Rgba([255, 255, 255, 255])
        );
    }

    #[test]
    fn save_ocr_png_fast_writes_valid_readable_png() -> anyhow::Result<()> {
        let dir = tempfile::tempdir()?;
        let rgba_path = dir.path().join("rgba.png");
        let rgb_path = dir.path().join("rgb.png");

        let mut rgba = ImageBuffer::from_pixel(32, 16, Rgba([250, 245, 240, 255]));
        rgba.put_pixel(3, 5, Rgba([12, 34, 56, 255]));
        save_ocr_png_fast(&DynamicImage::ImageRgba8(rgba), &rgba_path)?;
        let decoded_rgba = image::open(&rgba_path)?.to_rgba8();
        assert_eq!(decoded_rgba.dimensions(), (32, 16));
        assert_eq!(*decoded_rgba.get_pixel(3, 5), Rgba([12, 34, 56, 255]));

        let rgb = ImageBuffer::from_pixel(24, 12, image::Rgb([100, 150, 200]));
        save_ocr_png_fast(&DynamicImage::ImageRgb8(rgb), &rgb_path)?;
        let decoded_rgb = image::open(&rgb_path)?.to_rgba8();
        assert_eq!(decoded_rgb.dimensions(), (24, 12));
        assert_eq!(*decoded_rgb.get_pixel(0, 0), Rgba([100, 150, 200, 255]));
        Ok(())
    }
}
