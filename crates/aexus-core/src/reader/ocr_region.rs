use super::ReaderError;
use crate::models::{AexusDocument, CodableRect, DocumentFormat};
use crate::ocr::{
    adaptive_region_ocr_scale, prepare_region_image, run_offline_ocr_with_options, OcrOptions,
    OcrResult,
};
use crate::pdf_engine::render_pdf_page_bytes_with_priority;
use crate::AexusDatabase;
use std::path::Path;

/// Recognize a normalized reader selection through the native OCR engine using default options.
pub fn run_ocr_on_region(
    db: &AexusDatabase,
    document_id: &str,
    page_index: i32,
    rect: CodableRect,
) -> Result<OcrResult, ReaderError> {
    run_ocr_on_region_with_options(db, document_id, page_index, rect, &OcrOptions::default())
}

/// Recognize a normalized reader selection with explicit OCR options, adaptive PDF scale,
/// virtual-PDF source resolution, and crop preprocessing.
pub fn run_ocr_on_region_with_options(
    db: &AexusDatabase,
    document_id: &str,
    page_index: i32,
    rect: CodableRect,
    options: &OcrOptions,
) -> Result<OcrResult, ReaderError> {
    let document = db
        .get_document(document_id)?
        .ok_or(ReaderError::OcrDocumentNotFound)?;
    if page_index < 0 || page_index >= document.page_count {
        return Err(ReaderError::PageOutOfRange);
    }
    if ![rect.x, rect.y, rect.width, rect.height]
        .iter()
        .all(|value| value.is_finite())
        || rect.width <= 0.0
        || rect.height <= 0.0
    {
        return Err(ReaderError::InvalidOcrRegion);
    }
    let scale = adaptive_region_ocr_scale(&rect);
    let image = page_image(db, &document, page_index, scale)?;
    let width = f64::from(image.width());
    let height = f64::from(image.height());
    let x = (rect.x.clamp(0.0, 1.0) * width).floor() as u32;
    let y = (rect.y.clamp(0.0, 1.0) * height).floor() as u32;
    let right = ((rect.x + rect.width).clamp(0.0, 1.0) * width).ceil() as u32;
    let bottom = ((rect.y + rect.height).clamp(0.0, 1.0) * height).ceil() as u32;
    if right <= x || bottom <= y {
        return Err(ReaderError::OcrRegionOutsidePage);
    }
    let cropped = image.crop_imm(x, y, right - x, bottom - y);
    let prepared = prepare_region_image(cropped);
    let directory = tempfile::tempdir()?;
    let path = directory.path().join("selection.png");
    prepared.save(&path)?;
    Ok(run_offline_ocr_with_options(&path, options)?)
}

fn page_image(
    db: &AexusDatabase,
    document: &AexusDocument,
    page_index: i32,
    scale: f32,
) -> Result<image::DynamicImage, ReaderError> {
    if let Some(layout) = &document.virtual_pdf {
        if let Some(vpage) = layout.pages.get(page_index as usize) {
            let source_doc = db
                .get_document(&vpage.document_id)?
                .ok_or(ReaderError::OcrDocumentNotFound)?;
            if vpage.page_index < 0 || vpage.page_index >= source_doc.page_count {
                return Err(ReaderError::PageOutOfRange);
            }
            return page_image_direct(&source_doc, vpage.page_index, scale);
        }
    }
    page_image_direct(document, page_index, scale)
}

fn page_image_direct(
    document: &AexusDocument,
    page_index: i32,
    scale: f32,
) -> Result<image::DynamicImage, ReaderError> {
    match document.format {
        DocumentFormat::Image => Ok(crate::document_ops::read_image(Path::new(&document.file_path))?),
        DocumentFormat::Pdf => {
            let tile = render_pdf_page_bytes_with_priority(
                Path::new(&document.file_path),
                page_index,
                scale,
                false,
                None,
                true,
                false,
            )?;
            Ok(image::load_from_memory(&tile.png)?)
        }
        _ => Err(ReaderError::UnsupportedOcrDocument),
    }
}
