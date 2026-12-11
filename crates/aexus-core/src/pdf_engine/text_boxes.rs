//! Shared text geometry for selection, overlays and source heading extraction.

use super::{geometry_config, line_bounds, PdfTextSpan};
use anyhow::{anyhow, Result};
use pdfium_render::prelude::{PdfPage, PdfPageText, PdfRect};

pub(super) fn page_text_boxes(
    page: &PdfPage<'_>,
    text: &PdfPageText<'_>,
    glyphs: bool,
) -> Result<Vec<PdfTextSpan>> {
    let (width, height, config) = geometry_config(page);
    let mut spans = Vec::new();
    let lines=(!glyphs).then(||line_bounds::PageLines::new(text));
    let mut append = |value: String, b: PdfRect| -> Result<()> {
        let mut xs = [0; 4];
        let mut ys = [0; 4];
        for (i, (x, y)) in [(b.left(), b.bottom()), (b.left(), b.top()),
                                (b.right(), b.top()), (b.right(), b.bottom())].into_iter().enumerate() {
            let (x, y) = page.points_to_pixels(x, y, &config)
                .map_err(|e| anyhow!("map PDF text bounds: {e}"))?;
            if glyphs && (!(0..=width).contains(&x) || !(0..=height).contains(&y)) {
                return Ok(());
            }
            xs[i] = x.clamp(0, width); ys[i] = y.clamp(0, height);
        }
        let (left, right) = xs.into_iter().fold((i32::MAX, i32::MIN), |(min, max), x| (min.min(x), max.max(x)));
        let (top, bottom) = ys.into_iter().fold((i32::MAX, i32::MIN), |(min, max), y| (min.min(y), max.max(y)));
        if right > left && bottom > top {
            let (line_bounds,writing_direction)=lines.as_ref().map(|lines|lines.measure(b,page,&config,width,height)).unwrap_or_default();
            spans.push(PdfTextSpan {
                text: value,
                line_bounds,
                writing_direction,
                x: f64::from(left) / f64::from(width),
                y: f64::from(top) / f64::from(height),
                width: f64::from(right - left) / f64::from(width),
                height: f64::from(bottom - top) / f64::from(height),
            });
        }
        Ok(())
    };
    if glyphs {
        let mut lead: Option<(u32,Option<PdfRect>)> = None;
        for ch in text.chars().iter() {
            let scalar = ch.unicode_value();
            let mut bounds = ch.tight_bounds().ok().filter(|r| r.width().value > 0. && r.height().value > 0.)
                .or_else(|| ch.loose_bounds().ok());
            // PDFium can return the UTF-16 code units separately for a ToUnicode ligature.
            if (0xd800..=0xdbff).contains(&scalar) {lead=Some((scalar,bounds));continue;}
            let previous=lead.take();
            let scalar=if (0xdc00..=0xdfff).contains(&scalar) {
                let Some((high,first))=previous else{continue;};
                bounds=match (first,bounds) {
                    (Some(a),Some(b))=>Some(PdfRect::new_from_values(a.bottom().value.min(b.bottom().value),a.left().value.min(b.left().value),a.top().value.max(b.top().value),a.right().value.max(b.right().value))),
                    (a,b)=>a.or(b),
                };
                0x10000+((high-0xd800)<<10)+(scalar-0xdc00)
            }else{scalar};
            if let (Some(value),Some(bounds))=(char::from_u32(scalar).filter(|c|!c.is_control()),bounds){
                append(value.to_string(), bounds)?;
            }
        }
    } else {
        for seg in text.segments().iter() {
            let value = seg.text();
            if !value.trim().is_empty() {
                append(value, seg.bounds())?;
            }
        }
    }
    Ok(spans)
}
