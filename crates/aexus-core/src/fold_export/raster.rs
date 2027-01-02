use super::budget::{self, Budget};
use super::plan::Page;
use super::text;
use super::types::{require, FoldExportErrorKind};
use crate::pdf_engine::{inherited_pdf_page_attribute as inherited, render_pdf_page_png_for_export, PdfExportWork};
use anyhow::{Context, Result};
use lopdf::{dictionary, Document, Object, ObjectId, Stream};
use std::path::Path;

fn image_page(
    doc: &mut Document, id: ObjectId, page: &Page, source: &Path,
    scale: f64, budget: &mut Budget, work: &PdfExportWork,
) -> Result<()> {
    let tile = render_pdf_page_png_for_export(source, page.orig, scale as f32, work)?;
    work.check()?;
    let image = image::load_from_memory(&tile.png)?.into_rgb8();
    require(image.width() > 0 && image.height() > 0
        && (image.width(), image.height()) == (tile.width_px, tile.height_px),
        FoldExportErrorKind::Pdf, "Invalid raster tile dimensions")?;
    let bands = page.pixel_bands(image.height())?;
    let rows = bands.iter().try_fold(0_u64, |rows, &(top, bottom)| {
        budget::sum("Retained raster rows", rows, u64::from(bottom - top))
    })?;
    // Actual PDFium dimensions may differ by a rounding pixel from the plan.
    let retained_bytes = budget.reserve_rgb(image.width(), rows)?;
    let stride = usize::try_from(budget::product("RGB row bytes", u64::from(image.width()), budget::RGB_CHANNELS)?)?;
    let mut bytes = Vec::new();
    bytes.try_reserve_exact(retained_bytes)?;
    for (top, bottom) in bands {
        work.check()?;
        let start = usize::try_from(top)?.checked_mul(stride).context("Raster row overflow")?;
        let end = usize::try_from(bottom)?.checked_mul(stride).context("Raster row overflow")?;
        for chunk in image.as_raw()[start..end].chunks(budget::IO_CHECKPOINT_BYTES) {
            work.check()?;
            bytes.extend_from_slice(chunk);
        }
    }
    let mut image = Stream::new(
        dictionary! {"Type"=>"XObject","Subtype"=>"Image","Width"=>i64::from(image.width()),
            "Height"=>i64::try_from(rows)?,"ColorSpace"=>"DeviceRGB","BitsPerComponent"=>8},
        bytes,
    );
    work.check()?;
    image.compress()?;
    let image = doc.add_object(image);
    let mut operations = format!("q {} 0 0 {} 0 0 cm /Slice Do Q\n", page.geometry.w, page.height).into_bytes();
    let (text, fonts) = text::retained_text(doc, page, source, work)?;
    operations.extend(text);
    let stream = doc.add_object(Stream::new(dictionary! {}, operations));
    let parent = doc.get_dictionary(id)?.get(b"Parent")?.clone();
    // Excluded source content and its resource references cannot survive a crop.
    let rect = vec![0.into(), 0.into(), Object::Real(page.geometry.w as f32), Object::Real(page.height as f32)];
    doc.objects.insert(id, dictionary! {
        "Type"=>"Page","Parent"=>parent,"MediaBox"=>rect.clone(),"CropBox"=>rect,"Rotate"=>0,
        "Contents"=>stream,"Resources"=>dictionary!{"XObject"=>dictionary!{"Slice"=>image},"Font"=>fonts}
    }.into());
    work.check()
}

pub(super) fn fold(
    source: &Path, target: &Path, pages: &[Page], expected_pages: usize,
    scale: f64, budget: &mut Budget, work: &PdfExportWork,
) -> Result<()> {
    work.check()?;
    let mut doc = Document::load(source)?;
    let ids = doc.get_pages();
    require(ids.len() == expected_pages, FoldExportErrorKind::Conflict,
        "Annotation export changed source pagination")?;
    let tree = doc.new_object_id();
    let mut children = Vec::new();
    for page in pages {
        work.check()?;
        let number = u32::try_from(page.orig)?.checked_add(1).context("Page index overflow")?;
        let id = *ids.get(&number).context("Missing marked PDF page")?;
        if page.needs_raster() { image_page(&mut doc, id, page, source, scale, budget, work)?; }
        let mut dictionary = dictionary! {"Type"=>"Page","Parent"=>tree};
        for key in [b"Resources".as_slice(), b"MediaBox", b"CropBox", b"Rotate"] {
            if let Some(value) = inherited(&doc, id, key)? { dictionary.set(key.to_vec(), value); }
        }
        for key in [b"Contents".as_slice(), b"Group", b"UserUnit"] {
            if let Ok(value) = doc.get_dictionary(id)?.get(key) { dictionary.set(key.to_vec(), value.clone()); }
        }
        doc.objects.insert(id, dictionary.into());
        children.push(Object::Reference(id));
    }
    doc.objects.insert(tree, dictionary! {
        "Type"=>"Pages","Count"=>i64::try_from(children.len())?,"Kids"=>children,
    }.into());
    let root = doc.add_object(dictionary! {"Type"=>"Catalog","Pages"=>tree});
    doc.trailer.set("Root", root);
    work.check()?;
    doc.prune_objects();
    work.check()?;
    crate::pdf_engine::evict_document(target);
    doc.save(target)?;
    work.check()
}
