use super::*;
mod searchable;
mod split;
mod vector;
use crate::pdf_engine::annotated_export::publish::transplant;
use anyhow::anyhow;
use lopdf::Dictionary;

// Isolated page for PDFium's color-sensitive dark filter and cut-boundary fallback.
fn single_page(src: &Document, page: ObjectId) -> Result<Vec<u8>> {
    let mut dst = Document::with_version("1.7");
    let catalog = dst.new_object_id();
    let tree = dst.new_object_id();
    let id = dst.new_object_id();
    let mut refs = HashMap::from([(page, id)]);
    let mut d = dictionary! {"Type"=>"Page","Parent"=>tree};
    for k in [b"Resources".as_slice(), b"MediaBox", b"CropBox", b"Rotate"] {
        if let Some(v) = inherited(src, page, k)? {
            d.set(k.to_vec(), transplant(&v, src, &mut dst, &mut refs, 0)?);
        }
    }
    for k in [b"Contents".as_slice(), b"Group", b"UserUnit"] {
        if let Ok(v) = src.get_dictionary(page)?.get(k) {
            d.set(k.to_vec(), transplant(v, src, &mut dst, &mut refs, 0)?);
        }
    }
    dst.objects.insert(id, d.into());
    dst.objects.insert(
        tree,
        dictionary! {"Type"=>"Pages","Kids"=>vec![Object::from(id)],"Count"=>1}.into(),
    );
    dst.objects.insert(
        catalog,
        dictionary! {"Type"=>"Catalog","Pages"=>tree}.into(),
    );
    dst.trailer.set("Root", catalog);
    let mut bytes = Vec::new();
    dst.save_to(&mut bytes)?;
    Ok(bytes)
}
fn numbers(doc: &Document, value: &Object) -> Result<Vec<f64>> {
    doc.dereference(value)?
        .1
        .as_array()?
        .iter()
        .map(|o| Ok(f64::from(doc.dereference(o)?.1.as_float()?)))
        .collect()
}
fn move_annot(doc: &Document, g: &Geometry, d: &mut Dictionary, delta: f64) -> Result<()> {
    let [_, _, c, e, _, _] = g.matrix();
    let (dx, dy) = (c * delta, e * delta);
    let move_values = |v: &Object| -> Result<Object> {
        let mut array = numbers(doc, v)?;
        ensure!(array.len() % 2 == 0, "malformed PDF annotation geometry");
        for p in array.chunks_exact_mut(2) {
            p[0] += dx;
            p[1] += dy;
        }
        Ok(nums(array))
    };
    for k in [b"Rect".as_slice(), b"QuadPoints", b"L", b"Vertices", b"CL"] {
        if let Ok(v) = d.get(k) {
            let moved = move_values(v)?;
            d.set(k.to_vec(), moved);
        }
    }
    if let Ok(v) = d.get(b"InkList") {
        let a = doc
            .dereference(v)?
            .1
            .as_array()?
            .iter()
            .map(move_values)
            .collect::<Result<Vec<_>>>()?;
        d.set("InkList", a);
    }
    Ok(())
}
fn raster_form(
    doc: &mut Document,
    target: ExportPage<'_>,
    cuts: &[f64],
    h: f64,
    shift: impl Fn(f64) -> f64,
    theme: ThemePreset,
) -> Result<ObjectId> {
    let g = target.geometry;
    let work = target.work;
    work.check()?;
    let input = single_page(doc, target.id)?;
    let pw = (g.w * 2.).ceil().clamp(32., 4096.) as i32;
    let ph = (g.h * 2.).ceil().clamp(32., 4096.) as i32;
    work.charge_raster(pw.try_into()?, ph.try_into()?)?;
    let (mut image, letters) = work.with_pdfium(move |engine, work| {
        use pdfium_render::prelude::*;
        let pdf = engine
            .load_pdf_from_byte_vec(input, None)
            .map_err(|e| anyhow!("load export paper: {e}"))?;
        let p = pdf
            .pages()
            .get(0)
            .map_err(|e| anyhow!("read export paper: {e}"))?;
        work.check()?;
        let bitmap = p
            .render_with_config(
                &PdfRenderConfig::new()
                    .set_target_size(pw, ph)
                    .render_annotations(false),
            )
            .map_err(|e| anyhow!("render export paper: {e}"))?;
        work.check()?;
        let image = bitmap.as_image().to_rgba8();
        let text = p
            .text()
            .map_err(|e| anyhow!("read visible source text: {e}"))?;
        let letters = searchable::capture(&text);
        Ok((image, letters))
    })?;
    let palette = theme_palette(theme);
    let base = rgb(palette.reader_paper_background).map(|c| (c * 255.).round() as u8);
    if palette.is_dark {
        crate::pdf_engine::apply_paper_theme(&mut image, base, true, true);
    } else if theme != ThemePreset::LightWhite {
        for pixel in image.pixels_mut() {
            for (channel, tint) in pixel.0[..3].iter_mut().zip(base) {
                *channel = ((u16::from(*channel) * u16::from(tint) + 127) / 255) as u8;
            }
        }
    }
    let image = image::DynamicImage::ImageRgba8(image).into_rgb8();
    let iw = image.width();
    let ih = image.height();
    let mut c = Canvas::new();
    c.color(rgb(palette.reader_paper_background), false);
    c.rect(Rect::new(0., 0., g.w, h), "f");
    let row = |y: f64| {
        ((1. - y / g.h) * f64::from(ih))
            .round()
            .clamp(0., f64::from(ih)) as u32
    };
    for span in cuts.windows(2) {
        work.check()?;
        let lo = span[0];
        let hi = span[1];
        if hi <= lo {
            continue;
        }
        let a = row(hi);
        let b = row(lo);
        if a >= b {
            continue;
        }
        let rgb = image::imageops::crop_imm(&image, 0, a, iw, b - a)
            .to_image()
            .into_raw();
        let id = image_object(doc, iw, b - a, rgb)?;
        let dy = shift((lo + hi) / 2.);
        c.image(id, Rect::new(0., lo + dy, g.w, hi + dy));
    }
    work.check()?;
    searchable::draw(&mut c, letters, g, shift)?;
    work.check()?;
    c.form(doc, g, target.fonts, Rect::new(0., 0., g.w, h))
}
pub(super) fn recompose(
    doc: &mut Document,
    target: ExportPage<'_>,
    inserts: &[(f64, f64)],
    bottom: f64,
    theme: ThemePreset,
) -> Result<()> {
    target.work.check()?;
    let page = target.id;
    let g = target.geometry;
    let shift = |y: f64| {
        bottom
            + inserts
                .iter()
                .filter(|(a, _)| *a < y)
                .map(|(_, h)| h)
                .sum::<f64>()
    };
    let h = g.h + bottom + inserts.iter().map(|(_, h)| h).sum::<f64>();
    let mut cuts = vec![0., g.h];
    cuts.extend(
        inserts
            .iter()
            .map(|(y, _)| *y)
            .filter(|y| *y > 0. && *y < g.h),
    );
    cuts.sort_by(f64::total_cmp);
    cuts.dedup();
    let is_dark = theme_palette(theme).is_dark;
    let form = if is_dark {
        raster_form(doc, target, &cuts, h, shift, theme)?
    } else {
        match vector::compose(doc, page, g, &cuts, h, shift, theme) {
            Ok(form) => form,
            Err(vector_error) => raster_form(doc, target, &cuts, h, shift, theme)
                .with_context(|| {
                    format!("source could not be safely composed as vector content: {vector_error}")
                })?,
        }
    };
    target.work.check()?;
    doc.get_dictionary_mut(page)?.remove(b"Contents");
    draw_form(doc, page, form)?;
    if inserts.is_empty() && bottom == 0. {
        return Ok(());
    }
    let mut moved = Vec::new();
    for ann in annots(doc, page)? {
        target.work.check()?;
        let d = doc.dereference(&ann)?.1.as_dict()?.clone();
        let raw = numbers(doc, d.get(b"Rect")?)?;
        ensure!(raw.len() == 4, "invalid annotation bounds");
        let original = Rect::new(raw[0], raw[1], raw[2], raw[3]);
        let b = Rect::bounds(&original.corners().map(|p| g.upright(p)))?;
        let slices = split::pieces(doc, g, &d, b, &cuts, shift)?;
        for (i, mut part) in slices.into_iter().enumerate() {
            part.set("P", page);
            let id = if i == 0 {
                if let Ok(id) = ann.as_reference() {
                    doc.objects.insert(id, part.into());
                    id
                } else {
                    doc.add_object(part)
                }
            } else {
                doc.add_object(part)
            };
            moved.push(id.into());
        }
    }
    doc.get_dictionary_mut(page)?
        .set("Annots", Object::Array(moved));
    Ok(())
}
