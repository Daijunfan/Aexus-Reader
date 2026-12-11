use super::*;
use lopdf::{dictionary, Dictionary, Object, Stream, StringFormat};
use std::fmt::Write as _;
pub(super) type Point = (f64, f64);
pub(super) type Color = [f64; 3];
pub(super) fn rgb(hex: &str) -> Color {
    let s = hex.trim_start_matches('#');
    std::array::from_fn(|i| {
        s.get(i * 2..i * 2 + 2)
            .and_then(|h| u8::from_str_radix(h, 16).ok())
            .unwrap_or(0) as f64
            / 255.
    })
}
pub(super) fn nums(v: impl IntoIterator<Item = f64>) -> Object {
    Object::Array(v.into_iter().map(Object::from).collect())
}
pub(super) fn utf16(s: &str, bom: bool) -> Object {
    let mut data = Vec::new();
    if bom {
        data.extend([0xfe, 0xff]);
    }
    for u in s.encode_utf16() {
        data.extend(u.to_be_bytes());
    }
    Object::String(data, StringFormat::Hexadecimal)
}
#[derive(Debug, Clone, Copy)]
pub(super) struct Rect {
    pub x: f64,
    pub y: f64,
    pub r: f64,
    pub t: f64,
}
impl Rect {
    pub fn new(x: f64, y: f64, r: f64, t: f64) -> Self {
        Self {
            x: x.min(r),
            y: y.min(t),
            r: x.max(r),
            t: y.max(t),
        }
    }
    pub fn w(self) -> f64 {
        self.r - self.x
    }
    pub fn h(self) -> f64 {
        self.t - self.y
    }
    pub fn array(self) -> Object {
        nums([self.x, self.y, self.r, self.t])
    }
    pub fn padded(self, d: f64) -> Self {
        Self::new(self.x - d, self.y - d, self.r + d, self.t + d)
    }
    pub fn corners(self) -> [Point; 4] {
        [
            (self.x, self.t),
            (self.r, self.t),
            (self.x, self.y),
            (self.r, self.y),
        ]
    }
    pub fn bounds(points: &[Point]) -> Result<Self> {
        let &(x, y) = points.first().context("empty PDF bounds")?;
        let mut b = Self::new(x, y, x, y);
        for &(x, y) in points {
            ensure!(x.is_finite() && y.is_finite(), "invalid PDF coordinates");
            b.x = b.x.min(x);
            b.y = b.y.min(y);
            b.r = b.r.max(x);
            b.t = b.t.max(y);
        }
        Ok(b)
    }
}
pub fn inherited(doc: &Document, mut id: ObjectId, key: &[u8]) -> Result<Option<Object>> {
    let mut visited = HashSet::new();
    loop {
        ensure!(visited.insert(id), "cyclic PDF page inheritance");
        let d = doc.get_dictionary(id)?;
        if let Ok(v) = d.get(key) {
            return Ok(Some(doc.dereference(v)?.1.clone()));
        }
        match d.get(b"Parent") {
            Ok(parent) => id = parent.as_reference()?,
            Err(_) => return Ok(None),
        }
    }
}
fn box_rect(doc: &Document, id: ObjectId, key: &[u8]) -> Result<Option<Rect>> {
    let Some(v) = inherited(doc, id, key)? else {
        return Ok(None);
    };
    let a = v.as_array()?;
    ensure!(a.len() == 4, "malformed PDF page bounds");
    let mut n = [0.; 4];
    for (i, v) in a.iter().enumerate() {
        n[i] = f64::from(doc.dereference(v)?.1.as_float()?);
        ensure!(n[i].is_finite(), "invalid page box");
    }
    Ok(Some(Rect::new(n[0], n[1], n[2], n[3])))
}
pub struct Geometry {
    media: Rect,
    crop: Rect,
    rotation: i64,
    pub w: f64,
    pub h: f64,
}
impl Geometry {
    /// Native MediaBox, clipped CropBox, and normalized page rotation.
    pub fn page_boxes(&self) -> ([f64; 4], [f64; 4], i64) {
        let m = self.media;
        let c = self.crop;
        ([m.x, m.y, m.r, m.t], [c.x, c.y, c.r, c.t], self.rotation)
    }

    pub fn read(doc: &Document, id: ObjectId) -> Result<Self> {
        let media = box_rect(doc, id, b"MediaBox")?.context("missing PDF MediaBox")?;
        let crop = box_rect(doc, id, b"CropBox")?.unwrap_or(media);
        let crop = Rect {
            x: crop.x.max(media.x),
            y: crop.y.max(media.y),
            r: crop.r.min(media.r),
            t: crop.t.min(media.t),
        };
        ensure!(crop.w() > 0. && crop.h() > 0., "empty PDF crop");
        let rotation = inherited(doc, id, b"Rotate")?
            .map(|r| r.as_i64())
            .transpose()?
            .unwrap_or(0)
            .rem_euclid(360);
        ensure!(
            [0, 90, 180, 270].contains(&rotation),
            "unsupported PDF rotation"
        );
        let (w, h) = if rotation % 180 == 0 {
            (crop.w(), crop.h())
        } else {
            (crop.h(), crop.w())
        };
        Ok(Self {
            media,
            crop,
            rotation,
            w,
            h,
        })
    }
    pub(super) fn matrix(&self) -> [f64; 6] {
        let c = self.crop;
        match self.rotation {
            90 => [0., 1., -1., 0., c.r, c.y],
            180 => [-1., 0., 0., -1., c.r, c.t],
            270 => [0., -1., 1., 0., c.x, c.t],
            _ => [1., 0., 0., 1., c.x, c.y],
        }
    }
    pub(super) fn native_anchor(&self, p: &CodablePoint) -> f64 {
        let raw = (
            self.media.x + p.x * self.media.w(),
            self.media.y + p.y * self.media.h(),
        );
        self.upright(raw).1.clamp(0., self.h)
    }
    pub(super) fn native(&self, p: Point) -> Point {
        let [a, b, c, d, e, f] = self.matrix();
        (a * p.0 + c * p.1 + e, b * p.0 + d * p.1 + f)
    }
    pub(super) fn upright(&self, p: Point) -> Point {
        let [a, b, c, d, e, f] = self.matrix();
        (a * (p.0 - e) + b * (p.1 - f), c * (p.0 - e) + d * (p.1 - f))
    }
    pub(super) fn point(&self, x: f64, y: f64, normalized: bool) -> Result<Point> {
        ensure!(
            x.is_finite() && y.is_finite(),
            "invalid PDF mark coordinates"
        );
        Ok(if normalized {
            (x * self.w, (1. - y) * self.h)
        } else {
            self.upright((x, y))
        })
    }
    pub(super) fn rect(&self, r: &CodableRect) -> Result<Rect> {
        let a = self.point(r.x, r.y, r.is_normalized)?;
        let b = self.point(r.x + r.width, r.y + r.height, r.is_normalized)?;
        Ok(Rect::new(a.0, a.1, b.0, b.1))
    }
    pub(super) fn native_bounds(&self, r: Rect) -> Result<Rect> {
        Rect::bounds(&r.corners().map(|p| self.native(p)))
    }
    pub(super) fn isolate(&self, doc: &mut Document, id: ObjectId) -> Result<()> {
        let c = self.crop;
        let begin = doc.add_object(Stream::new(
            dictionary! {},
            format!("q {} {} {} {} re W n\n", c.x, c.y, c.w(), c.h()).into_bytes(),
        ));
        let end = doc.add_object(Stream::new(dictionary! {}, b"\nQ\n".to_vec()));
        let mut contents = vec![begin.into()];
        contents.extend(doc.get_page_contents(id).into_iter().map(Object::from));
        contents.push(end.into());
        doc.get_dictionary_mut(id)?.set("Contents", contents);
        Ok(())
    }
    pub(super) fn resize(&self, doc: &mut Document, id: ObjectId, width: f64, height: f64) -> Result<()> {
        let b = self
            .native_bounds(Rect::new(0., 0., width, height))?
            .array();
        let p = doc.get_dictionary_mut(id)?;
        p.set("MediaBox", b.clone());
        p.set("CropBox", b);
        Ok(())
    }
}
mod fonts;
pub(super) use fonts::{make_fonts, text_extents, text_width, Face, Fonts};

pub(super) struct Canvas {
    pub ops: String,
    gs: Dictionary,
    used_fonts: BTreeSet<usize>,
    images: Dictionary,
}
impl Canvas {
    pub fn new() -> Self {
        Self {
            ops: String::new(),
            gs: Dictionary::new(),
            used_fonts: BTreeSet::new(),
            images: Dictionary::new(),
        }
    }
    pub fn color(&mut self, c: Color, stroke: bool) {
        let cmd = if stroke { "RG" } else { "rg" };
        let _ = writeln!(self.ops, "{} {} {} {}", c[0], c[1], c[2], cmd);
    }
    pub fn opacity(&mut self, alpha: f64, multiply: bool) {
        let key = format!("S{}", self.gs.len());
        self.gs.set(key.as_bytes().to_vec(),dictionary!{"Type"=>"ExtGState","ca"=>alpha,"CA"=>alpha,"BM"=>if multiply{"Multiply"}else{"Normal"}});
        let _ = writeln!(self.ops, "/{key} gs");
    }
    pub fn rect(&mut self, r: Rect, paint: &str) {
        let _ = writeln!(self.ops, "{} {} {} {} re {}", r.x, r.y, r.w(), r.h(), paint);
    }
    pub fn line(&mut self, pts: &[Point]) {
        if let Some((head, rest)) = pts.split_first() {
            let _ = writeln!(self.ops, "{} {} m", head.0, head.1);
            for &(x, y) in rest {
                let _ = writeln!(self.ops, "{x} {y} l");
            }
            self.ops.push_str("S\n");
        }
    }
    pub fn width(&mut self, w: f64) {
        let _ = writeln!(self.ops, "{w} w 1 J 1 j");
    }
    pub fn text(&mut self, x: f64, y: f64, size: f64, s: &str) {
        self.styled_text(x, y, size, s, Face::Regular);
    }
    pub fn styled_text(&mut self, x: f64, y: f64, size: f64, s: &str, face: Face) {
        let mut pen = x;
        let mut origin = x;
        let mut current = None;
        let mut hex = String::new();
        let flush = |this: &mut Self, key: Option<usize>, hex: &mut String, origin: f64| {
            let Some(key) = key else { return };
            if hex.is_empty() {
                return;
            }
            this.used_fonts.insert(key);
            let name = fonts::prefix(key);
            // The unembedded standard CJK font has only a regular face; shear its
            // text matrix or add a hairline stroke for italic and bold fallback.
            let slant =
                if key == 5 && matches!(face, Face::Italic | Face::BoldItalic | Face::MathItalic) {
                    0.19
                } else {
                    0.
                };
            let synthetic =
                key == 5 && matches!(face, Face::Bold | Face::BoldItalic | Face::MathBold);
            if synthetic {
                let _ = writeln!(this.ops, "q {} w 1 j", size * 0.025);
            }
            let bold = if synthetic { "2 Tr" } else { "" };
            let _ = writeln!(
                this.ops,
                "BT {bold} /{name} {size} Tf 1 0 {slant} 1 {origin} {y} Tm <{hex}> Tj ET"
            );
            if synthetic {
                this.ops.push_str("Q\n");
            }
            hex.clear();
        };
        for ch in s.chars().filter(|c| !c.is_control()) {
            let glyph = fonts::glyph(ch, face);
            if current != Some(glyph.key) {
                flush(self, current, &mut hex, origin);
                current = Some(glyph.key);
                origin = pen;
            }
            match glyph.key {
                0..=4 => {
                    let _ = write!(hex, "{:02X}", glyph.code);
                }
                5 => {
                    let mut buf = [0u16; 2];
                    for u in ch.encode_utf16(&mut buf) {
                        let _ = write!(hex, "{:04X}", *u);
                    }
                }
                _ => {
                    let _ = write!(hex, "{:04X}", glyph.code);
                }
            }
            pen += glyph.width * size;
        }
        flush(self, current, &mut hex, origin);
    }
    pub fn image(&mut self, id: ObjectId, r: Rect) {
        let name = format!("Image{}", self.images.len());
        self.images.set(name.as_bytes().to_vec(), id);
        let _ = writeln!(
            self.ops,
            "q {} 0 0 {} {} {} cm /{name} Do Q",
            r.w(),
            r.h(),
            r.x,
            r.y
        );
    }
    pub fn form(
        self,
        doc: &mut Document,
        g: &Geometry,
        font: &Fonts,
        display_box: Rect,
    ) -> Result<ObjectId> {
        let [a, b, c, d, e, f] = g.matrix();
        let ops = format!("q {a} {b} {c} {d} {e} {f} cm\n{}\nQ", self.ops);
        let resources = dictionary! {"Font"=>font.resources(&self.used_fonts),"ExtGState"=>self.gs,"XObject"=>self.images};
        let mut stream = Stream::new(
            dictionary! {"Type"=>"XObject","Subtype"=>"Form","BBox"=>g.native_bounds(display_box)?.array(),"Resources"=>resources},
            ops.into_bytes(),
        );
        stream.compress()?;
        Ok(doc.add_object(stream))
    }
}
pub(super) fn advance(c: char, size: f64) -> f64 {
    fonts::glyph(c, Face::Regular).width * size
}
pub(super) fn wrap(s: &str, size: f64, width: f64) -> Vec<String> {
    let mut lines = Vec::new();
    for paragraph in s.lines() {
        let mut line = String::new();
        let mut used = 0.;
        for c in paragraph.chars() {
            let w = advance(c, size);
            if !line.is_empty() && used + w > width {
                lines.push(std::mem::take(&mut line));
                used = 0.;
            }
            line.push(c);
            used += w;
        }
        lines.push(line);
    }
    lines
}
pub(super) fn draw_form(doc: &mut Document, page: ObjectId, id: ObjectId) -> Result<()> {
    let mut resources = inherited(doc, page, b"Resources")?
        .and_then(|v| v.as_dict().ok().cloned())
        .unwrap_or_default();
    let mut xobjs = resources
        .get(b"XObject")
        .ok()
        .map(|r| doc.dereference(r).and_then(|(_, o)| o.as_dict()).cloned())
        .transpose()?
        .unwrap_or_default();
    let mut key = format!("AexusLayer{}", id.0);
    while xobjs.has(key.as_bytes()) {
        key.push('x');
    }
    xobjs.set(key.as_bytes().to_vec(), id);
    resources.set("XObject", xobjs);
    doc.get_dictionary_mut(page)?.set("Resources", resources);
    doc.add_page_contents(page, format!("q /{key} Do Q\n").into_bytes())?;
    Ok(())
}
pub(super) fn annots(doc: &Document, id: ObjectId) -> Result<Vec<Object>> {
    let p = doc.get_dictionary(id)?;
    let Ok(a) = p.get(b"Annots") else {
        return Ok(vec![]);
    };
    Ok(doc.dereference(a)?.1.as_array()?.clone())
}
pub(super) fn append_annot(doc: &mut Document, page: ObjectId, d: Dictionary) -> Result<()> {
    let mut a = annots(doc, page)?;
    a.push(doc.add_object(d).into());
    doc.get_dictionary_mut(page)?.set("Annots", a);
    Ok(())
}
pub(super) fn install_order(doc: &mut Document, ordered: &[ObjectId]) -> Result<()> {
    let root = doc.catalog()?.get(b"Pages")?.as_reference()?;
    for &p in ordered {
        let mut values = Vec::new();
        for k in [b"Resources".as_slice(), b"MediaBox", b"CropBox", b"Rotate"] {
            if let Some(v) = inherited(doc, p, k)? {
                values.push((k, v));
            }
        }
        let dict = doc.get_dictionary_mut(p)?;
        for (k, v) in values {
            dict.set(k.to_vec(), v);
        }
        dict.set("Parent", root);
    }
    let d = doc.get_dictionary_mut(root)?;
    d.set(
        "Kids",
        ordered
            .iter()
            .copied()
            .map(Object::from)
            .collect::<Vec<_>>(),
    );
    d.set("Count", i64::try_from(ordered.len())?);
    Ok(())
}
