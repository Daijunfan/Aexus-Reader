use super::page::*;
use super::*;
use lopdf::{dictionary, Dictionary, Object};
use std::fmt::Write as _;

pub(super) fn located(
    path: &Path,
    index: i32,
    queries: Vec<String>,
) -> Result<HashMap<String, Vec<CodableRect>>> {
    if queries.is_empty() {
        return Ok(HashMap::new());
    }
    let path = path.to_owned();
    super::super::with_pdfium(move |pdfium| {
        use pdfium_render::prelude::PdfSearchOptions;
        let pdf = pdfium
            .load_pdf_from_file(&path, None)
            .map_err(|e| anyhow::anyhow!("open PDF for text lookup: {e}"))?;
        let page = pdf
            .pages()
            .get(super::super::checked_page_index(index, pdf.pages().len())?)
            .map_err(|e| anyhow::anyhow!("read PDF page: {e}"))?;
        let text = page
            .text()
            .map_err(|e| anyhow::anyhow!("read PDF text: {e}"))?;
        let mut map = HashMap::new();
        for query in queries {
            if map.contains_key(&query) {
                continue;
            }
            let prefix = query.trim().chars().take(48).collect::<String>();
            let search = text
                .search(&prefix, &PdfSearchOptions::new())
                .map_err(|e| anyhow::anyhow!("search PDF: {e}"))?;
            let mut rects = Vec::new();
            if let Some(segments) = search.find_next() {
                for s in segments.iter() {
                    let b = s.bounds();
                    rects.push(CodableRect {
                        x: b.left().value.into(),
                        y: b.bottom().value.into(),
                        width: f64::from(b.right().value - b.left().value),
                        height: f64::from(b.top().value - b.bottom().value),
                        is_normalized: false,
                    });
                }
            }
            map.insert(query, rects);
        }
        Ok(map)
    })
}
fn raw_points(g: &Geometry, points: &[Point]) -> Object {
    nums(points.iter().flat_map(|p| {
        let (x, y) = g.native(*p);
        [x, y]
    }))
}
fn swatch(i: i32) -> &'static crate::HighlightSwatch {
    &crate::highlight_palette()[i.clamp(0, 15) as usize]
}
pub(super) fn popup(ex: &Excerpt, node: Option<&MindMapNode>) -> String {
    let mut lines = Vec::new();
    if let Some(s) = ex.comment_text.as_deref().filter(|s| !s.trim().is_empty()) {
        lines.push(s);
    }
    if let Some(n) = node {
        if !n.body_text.trim().is_empty() && n.body_text != ex.text {
            lines.push(&n.body_text);
        }
        for b in &n.comments {
            if !b.content.trim().is_empty() {
                lines.push(&b.content);
            }
        }
    }
    if !ex.tags.is_empty() {
        return [
            lines.join("\n"),
            ex.tags
                .iter()
                .map(|v| format!("#{v}"))
                .collect::<Vec<_>>()
                .join(" "),
        ]
        .into_iter()
        .filter(|s| !s.is_empty())
        .collect::<Vec<_>>()
        .join("\n");
    }
    lines.join("\n")
}
pub(super) fn finish(
    doc: &mut Document,
    page: ObjectId,
    g: &Geometry,
    font: &Fonts,
    canvas: Canvas,
    bounds: Rect,
    mut spec: Dictionary,
    mode: PdfExportMode,
) -> Result<()> {
    let form = canvas.form(doc, g, font, bounds)?;
    if mode == PdfExportMode::Flattened {
        return draw_form(doc, page, form);
    }
    spec.set("Type", "Annot");
    spec.set("Rect", g.native_bounds(bounds)?.array());
    spec.set("F", 4);
    spec.set("P", page);
    spec.set("T", utf16("Aexus Reader", true));
    spec.set("AP", dictionary! {"N"=>form});
    append_annot(doc, page, spec)
}
pub(super) fn excerpt(
    doc: &mut Document,
    page: ObjectId,
    g: &Geometry,
    font: &Fonts,
    ex: &Excerpt,
    node: Option<&MindMapNode>,
    rects: &[Rect],
    options: &PdfExportOptions,
) -> Result<()> {
    let sw = swatch(ex.color_index);
    let color = rgb(sw.base);
    let edge = rgb(sw.card_header);
    let note = popup(ex, node);
    for (i, &r) in rects
        .iter()
        .enumerate()
        .filter(|(_, r)| r.w() > 0. && r.h() > 0.)
    {
        let image = matches!(ex.kind, ExcerptKind::RectImage | ExcerptKind::LassoImage);
        let mut canvas = Canvas::new();
        let mut spec = dictionary! {"NM"=>utf16(&format!("{}-{i}",ex.id),true),"Contents"=>utf16(&ex.text,true)};
        let bbox = if image {
            canvas.ops.push_str("q\n");
            canvas.opacity(0.12, false);
            canvas.color(color, false);
            canvas.rect(r, "f");
            canvas.ops.push_str("Q\n");
            canvas.opacity(0.84, false);
            canvas.color(edge, true);
            canvas.width(1.25);
            canvas.ops.push_str("[4 3] 0 d\n");
            canvas.rect(r, "S");
            spec.set("Subtype", "Square");
            spec.set("C", nums(edge));
            spec.set("IC", nums(color));
            spec.set("BS", dictionary! {"W"=>1.25,"S"=>"D","D"=>nums([4.,3.])});
            r.padded(1.0)
        } else {
            canvas.opacity(0.42, true);
            canvas.color(color, false);
            canvas.rect(r, "f");
            spec.set("Subtype", "Highlight");
            spec.set("C", nums(color));
            spec.set("CA", 0.42);
            spec.set("QuadPoints", raw_points(g, &r.corners()));
            r
        };
        finish(doc, page, g, font, canvas, bbox, spec, options.mode)?;
        if i == 0 && options.include_popup_notes && !note.is_empty() {
            let x = (r.r + 3.).min((g.w - 18.).max(0.));
            let y = (r.t - 16.).clamp(0., (g.h - 16.).max(0.));
            let icon = Rect::new(x, y, x + 14., y + 14.);
            let mut c = Canvas::new();
            c.color(edge, false);
            c.rect(icon, "f");
            c.color([1.; 3], true);
            c.width(1.);
            for off in [4., 7., 10.] {
                c.line(&[(x + 3., y + off), (x + 10., y + off)]);
            }
            let spec = dictionary! {"Subtype"=>"Text","Name"=>"Comment","NM"=>utf16(&format!("{}-comment",ex.id),true),"C"=>nums(edge),"Contents"=>utf16(&note,true)};
            finish(doc, page, g, font, c, icon, spec, options.mode)?;
        }
    }
    Ok(())
}
pub(super) fn stroke(
    doc: &mut Document,
    page: ObjectId,
    g: &Geometry,
    font: &Fonts,
    annotation: &PageAnnotation,
    mode: PdfExportMode,
) -> Result<bool> {
    let a = annotation;
    let r = g.rect(&a.rect)?;
    let mut pts = a
        .points
        .iter()
        .map(|p| g.point(p.x, p.y, a.rect.is_normalized))
        .collect::<Result<Vec<_>>>()?;
    ensure!(
        a.line_width.is_finite() && a.opacity.is_finite(),
        "invalid pen style"
    );
    let width = a.line_width.max(1.);
    let highlighter = a.kind == AnnotationKind::HighlighterStroke;
    let alpha = a.opacity.clamp(0.08, if highlighter { 0.38 } else { 1. });
    let color = rgb(swatch(a.color_index).base);
    let mut c = Canvas::new();
    c.opacity(alpha, highlighter);
    c.color(color, true);
    c.color(color, false);
    c.width(width);
    let mut spec = dictionary! {"NM"=>utf16(&a.id,true),"C"=>nums(color),"CA"=>alpha,"BS"=>dictionary!{"W"=>width},"Border"=>nums([0.,0.,width])};
    let bounds = match a.kind {
        AnnotationKind::InkPen | AnnotationKind::HighlighterStroke => {
            if pts.is_empty() {
                return Ok(false);
            }
            if pts.len() == 1 {
                pts.push((pts[0].0 + 0.01, pts[0].1));
            }
            c.line(&pts);
            spec.set("Subtype", "Ink");
            spec.set("InkList", vec![raw_points(g, &pts)]);
            Rect::bounds(&pts)?.padded(width.max(2.))
        }
        AnnotationKind::Line | AnnotationKind::Arrow => {
            if pts.len() < 2 {
                pts = vec![(r.x, r.y), (r.r, r.t)];
            }
            let p = pts[0];
            let q = *pts.last().context("missing line endpoint")?;
            c.line(&[p, q]);
            spec.set("Subtype", "Line");
            spec.set("L", raw_points(g, &[p, q]));
            let mut bound = vec![p, q];
            if a.kind == AnnotationKind::Arrow {
                let theta = (p.1 - q.1).atan2(p.0 - q.0);
                let len = (width * 4.).max(8.).min((p.0 - q.0).hypot(p.1 - q.1));
                let l = (
                    q.0 + len * (theta - 0.48).cos(),
                    q.1 + len * (theta - 0.48).sin(),
                );
                let r = (
                    q.0 + len * (theta + 0.48).cos(),
                    q.1 + len * (theta + 0.48).sin(),
                );
                c.line(&[l, q, r]);
                bound.extend([l, r]);
                spec.set("LE", vec![Object::from("None"), Object::from("OpenArrow")]);
            }
            Rect::bounds(&bound)?.padded(width.max(2.))
        }
        AnnotationKind::Textbox => {
            if r.w() <= 1. || r.h() <= 1. {
                return Ok(false);
            }
            let text = a.text_content.as_deref().unwrap_or("");
            c.color([1.; 3], false);
            c.rect(r, "f");
            c.color([0.12; 3], false);
            c.ops.push_str("q\n");
            c.rect(r, "W n");
            for (i, line) in wrap(text, 12., (r.w() - 6.).max(1.)).iter().enumerate() {
                c.text(r.x + 3., r.t - 13. - i as f64 * 14., 12., line);
            }
            c.ops.push_str("Q\n");
            spec.set("Subtype", "FreeText");
            spec.set("Contents", utf16(text, true));
            spec.set("DA", Object::string_literal("/Helv 12 Tf 0.12 g"));
            r
        }
        AnnotationKind::Rect | AnnotationKind::Ellipse => {
            if r.w() <= 1. || r.h() <= 1. {
                return Ok(false);
            }
            if a.kind == AnnotationKind::Rect {
                c.rect(r, "S");
                spec.set("Subtype", "Square");
            } else {
                let (cx, cy) = ((r.x + r.r) / 2., (r.y + r.t) / 2.);
                let kx = r.w() / 2. * 0.55228475;
                let ky = r.h() / 2. * 0.55228475;
                let _=writeln!(c.ops,"{} {} m {} {} {} {} {} {} c {} {} {} {} {} {} c {} {} {} {} {} {} c {} {} {} {} {} {} c S",
                    r.r,cy,r.r,cy+ky,cx+kx,r.t,cx,r.t,cx-kx,r.t,r.x,cy+ky,r.x,cy,r.x,cy-ky,cx-kx,r.y,cx,r.y,cx+kx,r.y,r.r,cy-ky,r.r,cy);
                spec.set("Subtype", "Circle");
            }
            r.padded(width / 2.)
        }
    };
    finish(doc, page, g, font, c, bounds, spec, mode)?;
    Ok(true)
}
