//! Paint saved excerpt geometry and ink onto the reader page surface.
use super::{page_source::{paint_svg, ReaderPage}, geometry::{area, stored_rect}};
use aexus_core::{
    models::{AnnotationKind, CodableRect, DocumentFormat, StudySet, ThemePreset},
    pdf_engine as pdf,
};
use anyhow::Result;
use image::RgbaImage;

pub(super) fn overlay(
    reader: &ReaderPage,
    page: i32,
    scope: Option<&StudySet>,
    theme: ThemePreset,
    img: &mut RgbaImage,
    w: f64,
    h: f64,
) -> Result<(usize, usize)> {
    let sid = scope.map_or("", |s| s.id.as_str());
    let ex = reader.db.list_excerpts(Some(sid), Some(&reader.doc.id))?;
    let marks = reader
        .db
        .list_annotations(sid, &reader.doc.id, Some(page))?;
    let palette = aexus_core::highlight_palette();
    let mut body = String::new();
    let (mut ex_n, mut ann_n) = (0usize, 0usize);
    for e in ex.iter().filter(|e| e.page_index == page) {
        let sw = &palette[e.color_index.clamp(0, 15) as usize];
        for &raw in &e.rects {
            let r = stored_rect(reader, page, raw, w, h)?;
            let fill = if theme == ThemePreset::DarkBlack {
                0.34
            } else {
                0.38
            };
            body.push_str(&format!("<rect x=\"{}\" y=\"{}\" width=\"{}\" height=\"{}\" rx=\"2.5\" fill=\"{}\" fill-opacity=\"{fill}\" stroke=\"{}\" stroke-opacity=\".85\" stroke-width=\"1.2\"/>",
                r.x*w,r.y*h,r.width*w,r.height*h,sw.base,sw.card_header));
            ex_n += 1;
        }
    }
    for m in marks {
        let sw = &palette[m.color_index.clamp(0, 15) as usize];
        let r = if m.rect.width > 0. && m.rect.height > 0. {
            stored_rect(reader, page, m.rect, w, h)?
        } else {
            area(0., 0., 0., 0.)
        };
        let (x, y, rw, rh) = (r.x * w, r.y * h, r.width * w, r.height * h);
        let high = m.kind == AnnotationKind::HighlighterStroke;
        let width = if high {
            (m.line_width * 3.).max(8.)
        } else {
            m.line_width.max(1.)
        };
        let stroke = if high { sw.base } else { sw.card_header };
        let opacity = if high {
            0.42
        } else {
            m.opacity.clamp(0.25, 1.)
        };
        let style=format!("fill=\"none\" stroke=\"{stroke}\" stroke-opacity=\"{opacity}\" stroke-width=\"{width}\" stroke-linejoin=\"round\" stroke-linecap=\"round\"");
        match m.kind {
            AnnotationKind::Ellipse=>body.push_str(&format!("<ellipse cx=\"{}\" cy=\"{}\" rx=\"{}\" ry=\"{}\" {style}/>",x+rw/2.,y+rh/2.,rw/2.,rh/2.)),
            AnnotationKind::Textbox=>body.push_str(&format!("<rect x=\"{x}\" y=\"{y}\" width=\"{rw}\" height=\"{rh}\" fill=\"{}\" fill-opacity=\".16\" stroke=\"{stroke}\" stroke-width=\"{width}\"/>",sw.base)),
            AnnotationKind::Rect=>body.push_str(&format!("<rect x=\"{x}\" y=\"{y}\" width=\"{rw}\" height=\"{rh}\" {style}/>")),
            _=>{
                let mut points=Vec::new();
                for p in &m.points {
                    if m.rect.is_normalized {points.push((p.x*w,p.y*h));}
                    else if reader.doc.format==DocumentFormat::Pdf {
                        let mapped=pdf::normalize_native_pdf_rect(&reader.path,page,CodableRect{x:p.x,y:p.y,width:0.,height:0.,is_normalized:false})?;
                        points.push((mapped.x*w,mapped.y*h));
                    }else{points.push((p.x,h-p.y));}
                }
                if matches!(m.kind,AnnotationKind::Line|AnnotationKind::Arrow) {
                    let first=points.first().copied().unwrap_or((x,y));let last=points.last().copied().unwrap_or((x+rw,y+rh));points=vec![first,last];
                }
                if points.len()>=2{let coords=points.into_iter().map(|(x,y)|format!("{x},{y}")).collect::<Vec<_>>().join(" ");
                    body.push_str(&format!("<polyline points=\"{coords}\" {style}/>"));}
                else if !points.is_empty(){let (x,y)=points[0];body.push_str(&format!("<circle cx=\"{x}\" cy=\"{y}\" r=\"{}\" fill=\"{stroke}\" opacity=\"{opacity}\"/>",width/2.));}
                else if rw>0. && rh>0.{body.push_str(&format!("<rect x=\"{x}\" y=\"{y}\" width=\"{rw}\" height=\"{rh}\" {style}/>"));}
                else{continue;}
            }
        }
        ann_n += 1;
    }
    if !body.is_empty() {
        let layer = paint_svg(&body, img.width(), img.height(), w, h, false)?;
        image::imageops::overlay(img, &layer, 0, 0);
    }
    Ok((ex_n, ann_n))
}
