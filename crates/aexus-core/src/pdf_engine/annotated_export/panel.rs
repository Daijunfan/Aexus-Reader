use super::page::*;
use super::*;
use crate::theme_palette;
use lopdf::{dictionary, Object, Stream};
use rusqlite::Connection;
use std::path::Component;
mod math;
mod paper;
mod rich_text;

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct Paper {
    id: String,
    pub page_index: i32,
    #[serde(default)]
    pub blocks: Vec<CommentBlock>,
    #[serde(default)]
    anchor_y: f64,
    #[serde(default)]
    anchor: Option<CodablePoint>,
    #[serde(default)]
    display_mode: Option<ExtendedNoteDisplayMode>,
    #[serde(default)]
    mode: Option<ExtendedNoteDisplayMode>,
    #[serde(default)]
    strokes: Vec<PaperStroke>,
    #[serde(default)]
    minimum_height: Option<f64>,
}
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct PaperStroke {
    points: Vec<CodablePoint>,
    color_index: i32,
    width: f64,
}
pub(super) struct Placement {
    opens: bool,
    width: f64,
}
impl Placement {
    pub fn load(db: &AexusDatabase) -> Result<Self> {
        let mode = crate::PreferenceCatalog::get(db, "reader.extended-note-mode")?;
        let width = crate::PreferenceCatalog::get(db, "reader.extended-note-margin-width")?
            .and_then(|s| s.parse::<f64>().ok())
            .unwrap_or(0.);
        Ok(Self {
            opens: mode.as_deref() == Some("margin"),
            width,
        })
    }
}
pub(super) fn notes_in(conn: &Connection, sid: &str, did: &str) -> Result<Vec<Paper>> {
    let mut s = conn.prepare(
        "SELECT payload_json FROM pdf_extended_notes
         WHERE coalesce(study_set_id,'')=? AND document_id=? AND payload_json IS NOT NULL
         ORDER BY page_index,rowid",
    )?;
    let mut out = vec![];
    for r in s.query_map([sid, did], |r| r.get::<_, String>(0))? {
        out.push(serde_json::from_str(&r?)?);
    }
    Ok(out)
}
pub(super) fn media_path(storage: &Path, value: &str) -> Result<PathBuf> {
    let p = Path::new(value);
    ensure!(
        !p.as_os_str().is_empty() && !p.components().any(|c| c == Component::ParentDir),
        "invalid media path"
    );
    let root = fs::canonicalize(storage)?;
    let file = if p.is_absolute() {
        p.into()
    } else if p.starts_with("Media") || p.starts_with("ManagedDocuments") {
        root.join(p)
    } else {
        root.join("Media").join(p)
    };
    let file = fs::canonicalize(file)?;
    ensure!(
        file.starts_with(root.join("Media")) || file.starts_with(root.join("ManagedDocuments")),
        "attachment outside the active library"
    );
    Ok(file)
}
pub(super) fn image_object(doc: &mut Document, w: u32, h: u32, rgb: Vec<u8>) -> Result<ObjectId> {
    let mut s = Stream::new(
        dictionary! {"Type"=>"XObject","Subtype"=>"Image","Width"=>w,"Height"=>h,"ColorSpace"=>"DeviceRGB","BitsPerComponent"=>8},
        rgb,
    );
    s.compress()?;
    Ok(doc.add_object(s))
}
struct Media<'a> {
    root: &'a Path,
    work: &'a PdfExportWork,
    cache: HashMap<PathBuf, (ObjectId, u32, u32)>,
}
impl Media<'_> {
    fn load(&mut self, doc: &mut Document, path: &str) -> Result<(ObjectId, u32, u32)> {
        self.work.check()?;
        let path = media_path(self.root, path)?;
        if let Some(v) = self.cache.get(&path) {
            return Ok(*v);
        }
        let reader = image::ImageReader::open(&path)?.with_guessed_format()?;
        let (w, h) = reader.into_dimensions()?;
        ensure!(
            w > 0 && h > 0 && u64::from(w) * u64::from(h) <= 48_000_000,
            "image exceeds PDF export dimensions"
        );
        self.work.charge_raster(w, h)?;
        let mut image = image::ImageReader::open(&path)?
            .with_guessed_format()?
            .decode()?
            .to_rgba8();
        // Composite transparent images onto white instead of turning uncovered pixels black.
        for p in image.pixels_mut() {
            let a = u32::from(p[3]);
            for ch in &mut p.0[..3] {
                *ch = ((u32::from(*ch) * a + 255 * (255 - a) + 127) / 255) as u8;
            }
        }
        let rgb = image::DynamicImage::ImageRgba8(image).into_rgb8();
        let id = image_object(doc, w, h, rgb.into_raw())?;
        let v = (id, w, h);
        self.cache.insert(path, v);
        Ok(v)
    }
}
#[derive(Clone)]
enum Row {
    Text(String),
    Markdown(rich_text::RichLine),
    Formula(math::Formula, f64),
    Image(ObjectId, f64, f64),
    Drawing(Vec<Vec<Point>>, f64, f64),
}
impl Row {
    fn editable_text(&self) -> Option<std::borrow::Cow<'_, str>> {
        match self {
            Self::Text(s) => Some(s.as_str().into()),
            Self::Markdown(line) => Some(line.text().into()),
            _ => None,
        }
    }
    fn height(&self) -> f64 {
        match self {
            Self::Text(_) => 15.,
            Self::Markdown(line) => line.height(),
            Self::Formula(_, height) => *height,
            Self::Image(_, _, h) | Self::Drawing(_, _, h) => h + 4.,
        }
    }
    fn draw(&self, c: &mut Canvas, x: f64, top: f64, color: Color) {
        c.color(color, false);
        match self {
            Self::Text(s) => c.text(x, top - 11., 11., s),
            Self::Markdown(line) => line.draw(c, x, top, color),
            Self::Formula(formula, _) => formula.draw(c, x, top, color),
            Self::Image(id, w, h) => c.image(*id, Rect::new(x, top - h, x + w, top)),
            Self::Drawing(paths, scale, _) => {
                c.color(color, true);
                c.width(1.8 * scale);
                for path in paths {
                    let mut p = path
                        .iter()
                        .map(|(a, b)| (x + a * scale, top - b * scale))
                        .collect::<Vec<_>>();
                    if p.len() == 1 {
                        p.push((p[0].0 + 0.01, p[0].1));
                    }
                    c.line(&p);
                }
            }
        }
    }
}
fn lines(rows: &mut Vec<Row>, s: &str, w: f64) {
    rows.extend(wrap(s, 11., w).into_iter().map(Row::Text));
}
fn media_row(
    rows: &mut Vec<Row>,
    media: &mut Media,
    doc: &mut Document,
    path: &str,
    w: f64,
    max_height: f64,
) -> Result<()> {
    let (id, iw, ih) = media.load(doc, path)?;
    let scale = (w / f64::from(iw))
        .min(max_height.max(1.) / f64::from(ih))
        .min(1.);
    rows.push(Row::Image(id, f64::from(iw) * scale, f64::from(ih) * scale));
    Ok(())
}
fn block_rows(
    rows: &mut Vec<Row>,
    media: &mut Media,
    doc: &mut Document,
    blocks: &[CommentBlock],
    excerpt_margin: bool,
    w: f64,
    max_height: f64,
) -> Result<()> {
    for b in blocks {
        media.work.check()?;
        if b.kind == CommentBlockKind::Markdown {
            if excerpt_margin {
                lines(rows, "批注", w);
            }
            let size = if excerpt_margin { 10. } else { 13. };
            rows.extend(
                rich_text::layout(&b.content, size, w)
                    .into_iter()
                    .map(Row::Markdown),
            );
            continue;
        }
        if b.kind == CommentBlockKind::Latex {
            let raw = b.content.trim();
            if raw.is_empty() {
                continue;
            }
            let strip = raw.trim_matches('$').trim();
            let tex = if strip.is_empty() { raw } else { strip };
            let size = if excerpt_margin { 10. } else { 17. };
            let mut formula = math::layout(tex, size, w)?;
            if excerpt_margin && formula.height() > max_height && max_height > 0. {
                formula = math::layout(tex, (size * max_height / formula.height()).max(1.), w)?;
            }
            let height = if excerpt_margin {
                formula.height() + 4.
            } else {
                formula.height().max(20.)
            };
            if formula.height() > 0. {
                rows.push(Row::Formula(formula, height));
            }
            if excerpt_margin {
                lines(rows, "公式", w);
                lines(rows, raw, w);
            }
            continue;
        }
        if b.kind == CommentBlockKind::Image {
            if let Some(p) = b.image_path.as_deref() {
                media_row(rows, media, doc, p, w, max_height)?;
            }
        }
        if b.kind == CommentBlockKind::Drawing && !b.drawing_strokes.is_empty() {
            let paths = b
                .drawing_strokes
                .iter()
                .map(|p| p.iter().map(|c| (c.x, c.y)).collect::<Vec<_>>())
                .collect::<Vec<_>>();
            let right = paths.iter().flatten().map(|p| p.0).fold(1., f64::max);
            let bottom = paths.iter().flatten().map(|p| p.1).fold(1., f64::max);
            let scale = (w / right).min(max_height.max(1.) / bottom).min(1.);
            rows.push(Row::Drawing(paths, scale, bottom * scale));
        }
        if !b.content.trim().is_empty() {
            lines(rows, &b.content, w);
        }
    }
    Ok(())
}
struct Card {
    rows: Vec<Row>,
    color: Color,
    tint: Color,
    anchor: Option<Point>,
}
struct NoteBand<'a> {
    note: &'a Paper,
    rows: Vec<Row>,
    anchor: f64,
    height: f64,
    width: f64,
    mode: ExtendedNoteDisplayMode,
    ink_scale: f64,
}
pub(super) fn compose(
    doc: &mut Document,
    target: ExportPage<'_>,
    theme: ThemePreset,
    storage: &Path,
    items: &[(&Excerpt, Option<&MindMapNode>, Vec<Rect>)],
    notes: &[&Paper],
    placement: &Placement,
) -> Result<Vec<ObjectId>> {
    let ExportPage { id: page, geometry: g, fonts: font, options: opts, .. } = target;
    let palette = theme_palette(theme);
    let mut media = Media {
        root: storage,
        work: target.work,
        cache: HashMap::new(),
    };
    let mut bands = Vec::new();
    let note_width = if placement.width > 0. {
        placement.width
    } else {
        (g.w * 0.45).clamp(180., 320.)
    };
    let mut margin = placement.opens;
    for &note in notes {
        target.work.check()?;
        let mut mode = note
            .display_mode
            .or(note.mode)
            .unwrap_or(ExtendedNoteDisplayMode::Embedded);
        if placement.opens && mode == ExtendedNoteDisplayMode::Collapsed {
            mode = ExtendedNoteDisplayMode::Margin;
        }
        let w = if mode == ExtendedNoteDisplayMode::Margin {
            margin = true;
            note_width
        } else {
            g.w
        };
        let anchor = if let Some(p) = &note.anchor {
            g.native_anchor(p)
        } else {
            (1. - note.anchor_y.clamp(0., 1.)) * g.h
        };
        let mut rows = vec![];
        if mode != ExtendedNoteDisplayMode::Collapsed {
            block_rows(
                &mut rows,
                &mut media,
                doc,
                &note.blocks,
                false,
                (w - 24.).max(1.),
                g.h.max(220.),
            )?;
        }
        let right = note
            .strokes
            .iter()
            .flat_map(|s| s.points.iter().map(move |p| p.x + s.width / 2.))
            .fold(1., f64::max);
        let ink_scale = (w / right).min(1.);
        let ink = note
            .strokes
            .iter()
            .flat_map(|s| {
                s.points
                    .iter()
                    .map(move |p| (p.y + s.width / 2.) * ink_scale)
            })
            .fold(0., f64::max);
        let height = if mode == ExtendedNoteDisplayMode::Collapsed {
            26.
        } else {
            (40. + rows.iter().map(Row::height).sum::<f64>())
                .max(ink + 6.)
                .max(note.minimum_height.unwrap_or(96.))
        };
        ensure!(
            height.is_finite() && height > 0.,
            "invalid PDF note dimensions"
        );
        bands.push(NoteBand {
            note,
            rows,
            anchor,
            height,
            width: w,
            mode,
            ink_scale,
        });
    }
    bands.sort_by(|a, b| b.anchor.total_cmp(&a.anchor));
    let inserts = bands
        .iter()
        .filter(|b| b.mode != ExtendedNoteDisplayMode::Margin)
        .map(|b| (b.anchor, b.height))
        .collect::<Vec<_>>();
    let total_inserts = inserts.iter().map(|(_, h)| h).sum::<f64>();
    let margins_needed = bands
        .iter()
        .filter(|b| b.mode == ExtendedNoteDisplayMode::Margin)
        .map(|b| b.height + 8.)
        .sum::<f64>();
    let height = (g.h + total_inserts).max(margins_needed);
    let bottom_extra = height - g.h - total_inserts;
    let shift = |y: f64| {
        bottom_extra
            + inserts
                .iter()
                .filter(|(a, _)| *a < y)
                .map(|(_, h)| h)
                .sum::<f64>()
    };
    if !inserts.is_empty()
        || bottom_extra > 0.
        || (opts.margin_column && theme != ThemePreset::LightWhite)
    {
        paper::recompose(
            doc,
            target,
            &inserts,
            bottom_extra,
            if opts.margin_column {
                theme
            } else {
                ThemePreset::LightWhite
            },
        )?;
    }
    let note_margin = if margin { note_width } else { 0. };
    let excerpt_margin = if opts.margin_column {
        opts.margin_width.max(180.)
    } else {
        0.
    };
    let width = g.w + note_margin + excerpt_margin;
    if width != g.w || height != g.h {
        g.resize(doc, page, width, height)?;
    }
    let mut canvas = Canvas::new();
    if note_margin > 0. {
        canvas.color(rgb("#F8FAF7"), false);
        canvas.rect(Rect::new(g.w, 0., g.w + note_margin, height), "f");
    }
    let mut top = height;
    let mut trailing = margins_needed;
    let mut used_above = 0.;
    for b in &bands {
        target.work.check()?;
        let (left, upper) = if b.mode == ExtendedNoteDisplayMode::Margin {
            let upper = (b.anchor + shift(b.anchor)).max(trailing - 8.).min(top);
            top = upper - b.height - 8.;
            trailing -= b.height + 8.;
            (g.w, upper)
        } else {
            let t = b.anchor + bottom_extra + total_inserts - used_above;
            used_above += b.height;
            (0., t)
        };
        let bounds = Rect::new(left, upper - b.height, left + b.width, upper);
        canvas.color(rgb("#F9FAF8"), false);
        canvas.rect(bounds, "f");
        canvas.color(rgb("#246B66"), false);
        canvas.rect(Rect::new(left, upper - b.height, left + 2., upper), "f");
        let collapsed = b.mode == ExtendedNoteDisplayMode::Collapsed;
        canvas.text(
            left + 12.,
            upper - 18.,
            10.,
            if collapsed {
                "笔记已折叠"
            } else {
                "扩展笔记"
            },
        );
        if !collapsed {
            let mut y = upper - 30.;
            for (i, row) in b.rows.iter().enumerate() {
                target.work.check()?;
                if let Some(s) = row.editable_text() {
                    if opts.mode == PdfExportMode::Editable && !s.is_empty() {
                        let mut content = Canvas::new();
                        row.draw(&mut content, left + 12., y, rgb("#242E33"));
                        let area = Rect::new(left + 12., y - row.height(), left + b.width - 10., y);
                        let annotation = dictionary! {"Subtype"=>"FreeText","Contents"=>utf16(s.as_ref(),true),"NM"=>utf16(&format!("{}-text-{i}",b.note.id),true),"DA"=>Object::string_literal("/Helv 11 Tf 0.14 g"),"Border"=>nums([0.,0.,0.])};
                        super::marks::finish(doc, target, content, area, annotation)?;
                    } else {
                        row.draw(&mut canvas, left + 12., y, rgb("#242E33"));
                    }
                } else {
                    row.draw(&mut canvas, left + 12., y, rgb("#242E33"));
                }
                y -= row.height();
            }
            for (i, s) in b.note.strokes.iter().enumerate() {
                ensure!(
                    s.width.is_finite() && s.width > 0.,
                    "invalid note ink width"
                );
                let mut pts = s
                    .points
                    .iter()
                    .map(|p| (left + p.x * b.ink_scale, upper - p.y * b.ink_scale))
                    .collect::<Vec<_>>();
                if pts.is_empty() {
                    continue;
                }
                if pts.len() == 1 {
                    pts.push((pts[0].0 + 0.01, pts[0].1));
                }
                let color = rgb(
                    crate::highlight_palette()[s.color_index.clamp(0, 15) as usize].card_header,
                );
                let width = s.width * b.ink_scale;
                if opts.mode == PdfExportMode::Editable {
                    let mut content = Canvas::new();
                    content.color(color, true);
                    content.width(width);
                    content.line(&pts);
                    let bounds = Rect::bounds(&pts)?.padded(width);
                    let raw = nums(pts.iter().flat_map(|p| {
                        let (x, y) = g.native(*p);
                        [x, y]
                    }));
                    let annotation = dictionary! {"Subtype"=>"Ink","NM"=>utf16(&format!("{}-ink-{i}",b.note.id),true),"C"=>nums(color),"BS"=>dictionary!{"W"=>width},"InkList"=>vec![raw]};
                    super::marks::finish(doc, target, content, bounds, annotation)?;
                } else {
                    canvas.color(color, true);
                    canvas.width(width);
                    canvas.line(&pts);
                }
            }
        }
    }
    let full = Rect::new(0., 0., width, height);
    if !canvas.ops.is_empty() {
        let form = canvas.form(doc, g, font, full)?;
        draw_form(doc, page, form)?;
    }
    if !opts.margin_column {
        return Ok(vec![page]);
    }
    ensure!(height > 48., "page is too small for an excerpt margin");
    let card_width = excerpt_margin - 24.;
    let inner = (card_width - 20.).max(1.);
    let max_rows = (height - 58.).max(1.);
    let mut cards = Vec::new();
    let mut sorted = items.iter().collect::<Vec<_>>();
    sorted.sort_by(|a, b| {
        b.2.first()
            .map_or(g.h, |r| r.t)
            .total_cmp(&a.2.first().map_or(g.h, |r| r.t))
            .then_with(|| a.0.id.cmp(&b.0.id))
    });
    for (ex, node, rects) in sorted {
        target.work.check()?;
        let sw = &crate::highlight_palette()[ex.color_index.clamp(0, 15) as usize];
        let mut rows = vec![];
        if matches!(ex.kind, ExcerptKind::RectImage | ExcerptKind::LassoImage) {
            if let Some(p) = ex.image_path.as_deref() {
                media_row(&mut rows, &mut media, doc, p, inner, max_rows - 4.)?;
            }
        }
        let text = if ex.text.trim().is_empty() {
            ex.ocr_text.as_deref().unwrap_or("")
        } else {
            &ex.text
        };
        lines(&mut rows, text, inner);
        if opts.include_popup_notes {
            if let Some(n) = node {
                if n.body_text.trim() != text.trim() {
                    lines(&mut rows, &n.body_text, inner);
                }
                block_rows(
                    &mut rows,
                    &mut media,
                    doc,
                    &n.comments,
                    true,
                    inner,
                    max_rows - 4.,
                )?;
            }
            if let Some(s) = &ex.comment_text {
                lines(&mut rows, s, inner);
            }
            if !ex.tags.is_empty() {
                lines(
                    &mut rows,
                    &ex.tags
                        .iter()
                        .map(|v| format!("#{v}"))
                        .collect::<Vec<_>>()
                        .join(" "),
                    inner,
                );
            }
        }
        let mut fragment = Vec::new();
        let mut filled = 0.;
        let mut anchor = rects.first().map(|r| (r.r, r.t + shift(r.t)));
        let tint = rgb(if palette.is_dark {
            sw.card_tint_dark
        } else {
            sw.card_tint_light
        });
        let color = rgb(sw.card_header);
        for row in rows {
            if !fragment.is_empty() && filled + row.height() > max_rows {
                cards.push(Card {
                    rows: std::mem::take(&mut fragment),
                    color,
                    tint,
                    anchor: anchor.take(),
                });
                filled = 0.;
            }
            filled += row.height();
            fragment.push(row);
        }
        if !fragment.is_empty() {
            cards.push(Card {
                rows: fragment,
                color,
                tint,
                anchor,
            });
        }
    }
    let mut sheets = vec![Vec::new()];
    let mut top = height - 20.;
    for card in cards {
        let h = card.rows.iter().map(Row::height).sum::<f64>() + 16.;
        if top - h < 10. && !sheets.last().is_some_and(Vec::is_empty) {
            sheets.push(Vec::new());
            top = height - 20.;
        }
        if sheets.len() == 1 {
            if let Some((_, anchor)) = card.anchor {
                top = top.min(anchor.max(h + 10.));
            }
        }
        sheets
            .last_mut()
            .context("missing PDF margin")?
            .push((card, top, h));
        top -= h + 8.;
    }
    let base = doc.get_dictionary(page)?.clone();
    let mut order = Vec::new();
    let left = g.w + note_margin;
    for (index, sheet) in sheets.into_iter().enumerate() {
        target.work.check()?;
        let sheet_id = if index == 0 {
            page
        } else {
            let mut copy = base.clone();
            copy.remove(b"Annots");
            let id = doc.add_object(copy);
            for ann in annots(doc, page)? {
                let mut a = doc.dereference(&ann)?.1.as_dict()?.clone();
                a.set("P", id);
                append_annot(doc, id, a)?;
            }
            id
        };
        let mut c = Canvas::new();
        c.color(rgb(palette.mind_map_background), false);
        c.rect(Rect::new(left, 0., width, height), "f");
        c.color(rgb(palette.divider), true);
        c.width(0.65);
        c.line(&[(left, 0.), (left, height)]);
        for (card, top, h) in sheet {
            target.work.check()?;
            let x = left + 12.;
            let bottom = top - h;
            if let Some((ax, ay)) = card.anchor {
                c.color(card.color, true);
                c.width(1.);
                c.line(&[(ax, ay), (left, ay), (x, top - 8.)]);
            }
            c.color(card.tint, false);
            c.rect(Rect::new(x, bottom, x + card_width, top), "f");
            c.color(card.color, false);
            c.rect(Rect::new(x, bottom, x + 3., top), "f");
            let mut y = top - 7.;
            for row in &card.rows {
                row.draw(&mut c, x + 10., y, rgb(palette.primary_text));
                y -= row.height();
            }
        }
        let form = c.form(doc, g, font, full)?;
        draw_form(doc, sheet_id, form)?;
        order.push(sheet_id);
    }
    Ok(order)
}
