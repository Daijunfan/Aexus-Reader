use super::*;
use lopdf::content::Content;
use std::fmt::Write as _;

#[derive(Clone, Copy)]
struct Matrix([f64; 6]);
impl Matrix {
    const ID: Self = Self([1., 0., 0., 1., 0., 0.]);
    fn read(ops: &[Object]) -> Result<Self> {
        ensure!(ops.len() == 6, "invalid PDF matrix");
        let mut m = [0.; 6];
        for (n, v) in m.iter_mut().zip(ops) {
            *n = f64::from(v.as_float()?);
            ensure!(n.is_finite(), "non-finite PDF matrix");
        }
        Ok(Self(m))
    }
    fn at(self, x: f64, y: f64) -> Point {
        let [a, b, c, d, e, f] = self.0;
        (a * x + c * y + e, b * x + d * y + f)
    }
    fn then(self, r: Self) -> Self {
        let [a, b, c, d, _, _] = self.0;
        let [g, h, i, j, k, l] = r.0;
        let (x, y) = self.at(k, l);
        Self([
            a * g + c * h,
            b * g + d * h,
            a * i + c * j,
            b * i + d * j,
            x,
            y,
        ])
    }
    fn offset(self, x: f64, y: f64) -> Self {
        self.then(Self([1., 0., 0., 1., x, y]))
    }
}
#[derive(Clone, Copy)]
struct State {
    ctm: Matrix,
    size: f64,
    rise: f64,
    leading: f64,
    vertical: bool,
    clip_text: bool,
    ascent: f64,
    descent: f64,
}
impl State {
    fn new() -> Self {
        Self {
            ctm: Matrix::ID,
            size: 1.,
            rise: 0.,
            leading: 0.,
            vertical: false,
            clip_text: false,
            ascent: 1.15,
            descent: -0.35,
        }
    }
}
fn dict(doc: &Document, o: &Object) -> Result<Dictionary> {
    Ok(doc.dereference(o)?.1.as_dict()?.clone())
}
fn resource(doc: &Document, r: &Dictionary, kind: &[u8], key: &[u8]) -> Result<Object> {
    Ok(doc
        .dereference(r.get(kind)?)?
        .1
        .as_dict()?
        .get(key)?
        .clone())
}
fn decoded(stream: &Stream) -> Result<Vec<u8>> {
    if stream.dict.has(b"Filter") {
        Ok(stream.decompressed_content()?)
    } else {
        Ok(stream.content.clone())
    }
}
fn contents(doc: &Document, page: ObjectId) -> Result<Stream> {
    let Some(raw) = doc.get_dictionary(page)?.get(b"Contents").ok() else {
        return Ok(Stream::new(Dictionary::new(), vec![]));
    };
    match doc.dereference(raw)?.1 {
        Object::Stream(s) => Ok(s.clone()),
        Object::Array(parts) => {
            let mut bytes = Vec::new();
            for p in parts {
                let s = doc.dereference(p)?.1.as_stream()?;
                bytes.extend(decoded(s)?);
                bytes.push(b'\n');
            }
            Ok(Stream::new(Dictionary::new(), bytes))
        }
        _ => Err(anyhow!("invalid source content streams")),
    }
}
fn font_state(doc: &Document, font: &Object, state: &mut State) -> Result<()> {
    let f = doc.dereference(font)?.1.as_dict()?;
    let enc = f
        .get(b"Encoding")
        .ok()
        .map(|e| doc.dereference(e).map(|(_, e)| e))
        .transpose()?;
    state.vertical = match enc {
        Some(Object::Name(n)) => n.ends_with(b"-V"),
        Some(Object::Stream(s)) => {
            s.dict.get(b"WMode").and_then(Object::as_i64).ok() == Some(1)
                || decoded(s)?.windows(8).any(|b| b == b"/WMode 1")
        }
        _ => false,
    };
    let descendant = f
        .get(b"DescendantFonts")
        .ok()
        .and_then(|v| doc.dereference(v).ok())
        .and_then(|(_, v)| v.as_array().ok())
        .and_then(|a| a.first())
        .and_then(|o| doc.dereference(o).ok())
        .and_then(|(_, v)| v.as_dict().ok())
        .unwrap_or(f);
    let metrics = descendant
        .get(b"FontDescriptor")
        .ok()
        .and_then(|o| doc.dereference(o).ok())
        .and_then(|(_, v)| v.as_dict().ok())
        .unwrap_or(descendant);
    state.ascent = 1.15;
    state.descent = -0.35;
    if let Ok(bbox) = metrics.get(b"FontBBox") {
        let r = numbers(doc, bbox)?;
        if r.len() == 4 {
            state.ascent = r[3] / 1000.;
            state.descent = r[1] / 1000.;
        }
    }
    ensure!(
        f.get(b"Subtype").and_then(Object::as_name).ok() != Some(b"Type3".as_slice()),
        "programmable glyph bounds require image composition"
    );
    Ok(())
}
struct Band<'a> {
    g: &'a Geometry,
    lo: f64,
    hi: f64,
}
impl Band<'_> {
    fn belongs(&self, state: State, line: Matrix) -> Result<bool> {
        let text = state.ctm.then(line);
        let y = |x, p| self.g.upright(text.at(x, p)).1;
        ensure!(
            !state.vertical && !state.clip_text && (y(1., 0.) - y(0., 0.)).abs() < 1e-8,
            "text advances or clips across paper bands"
        );
        let a = y(0., state.rise + state.size * state.descent);
        let b = y(0., state.rise + state.size * state.ascent);
        let low = a.min(b);
        let high = a.max(b);
        // If a cut could divide a glyph, leave its two pieces to the source-rendering
        // path. No second visible or invisible copy of the same text is emitted.
        for cut in [self.lo, self.hi] {
            if cut > 0. && cut < self.g.h {
                ensure!(
                    !(low < cut && cut < high),
                    "paper boundary intersects a glyph box"
                );
            }
        }
        let mid = (low + high) * 0.5;
        Ok(mid >= self.lo && mid < self.hi)
    }
    fn form_bounds(&self, m: Matrix, doc: &Document, stream: &Stream) -> Result<Rect> {
        let n = numbers(doc, stream.dict.get(b"BBox")?)?;
        ensure!(n.len() == 4, "invalid PDF form bounds");
        Rect::bounds(
            &Rect::new(n[0], n[1], n[2], n[3])
                .corners()
                .map(|(x, y)| self.g.upright(m.at(x, y))),
        )
    }
    fn filter(
        &self,
        doc: &mut Document,
        original: &Stream,
        res: &Dictionary,
        mut state: State,
        depth: usize,
    ) -> Result<Stream> {
        ensure!(depth < 32, "recursive or excessively nested PDF form");
        let mut resources = res.clone();
        let mut xobjects = res
            .get(b"XObject")
            .ok()
            .map(|v| dict(doc, v))
            .transpose()?
            .unwrap_or_default();
        let mut bytes = decoded(original)?;
        // Some lopdf parser configurations accept a parsed prefix. The terminal
        // operator makes a truncated stream distinguishable from a complete one.
        bytes.extend_from_slice(b"\nAexusEndOfSourceStream\n");
        let mut content = Content::decode(&bytes)?;
        ensure!(content.operations.pop().is_some_and(|op|op.operator=="AexusEndOfSourceStream" && op.operands.is_empty()),"incomplete source content decode");
        let mut stack = Vec::new();
        let mut line = Matrix::ID;
        let mut out = Vec::with_capacity(content.operations.len());
        for mut op in content.operations.drain(..) {
            let val = |i: usize| -> Result<f64> {
                Ok(f64::from(
                    op.operands
                        .get(i)
                        .context("missing PDF operand")?
                        .as_float()?,
                ))
            };
            match op.operator.as_str() {
                "q" => stack.push(state),
                "Q" => state = stack.pop().context("unbalanced PDF graphics state")?,
                "cm" => state.ctm = state.ctm.then(Matrix::read(&op.operands)?),
                "BT" => line = Matrix::ID,
                "Tm" => line = Matrix::read(&op.operands)?,
                "TL" => state.leading = val(0)?,
                "Ts" => state.rise = val(0)?,
                "Tr" => state.clip_text = val(0)? >= 4.,
                "Td" | "TD" => {
                    let x = val(0)?;
                    let y = val(1)?;
                    if op.operator == "TD" {
                        state.leading = -y;
                    }
                    line = line.offset(x, y);
                }
                "T*" => line = line.offset(0., -state.leading),
                "Tf" => {
                    let key = op
                        .operands
                        .first()
                        .context("missing font name")?
                        .as_name()?;
                    state.size = val(1)?;
                    let font = resource(doc, res, b"Font", key)?;
                    font_state(doc, &font, &mut state)?;
                }
                "gs" => {
                    let key = op
                        .operands
                        .first()
                        .context("missing graphics state")?
                        .as_name()?;
                    let gs = dict(doc, &resource(doc, res, b"ExtGState", key)?)?;
                    if let Ok(font) = gs.get(b"Font") {
                        let font = doc.dereference(font)?.1.as_array()?;
                        ensure!(font.len() == 2, "invalid graphics-state font");
                        state.size = f64::from(font[1].as_float()?);
                        font_state(doc, &font[0], &mut state)?;
                    }
                }
                "Tj" | "TJ" | "'" | "\"" => {
                    if matches!(op.operator.as_str(), "'" | "\"") {
                        line = line.offset(0., -state.leading);
                    }
                    if !self.belongs(state, line)? {
                        // Retain quote's line/spacing effects. Horizontal advances in a line
                        // belong to one band. Td/T*/Tm reset the next line independently.
                        let last = op
                            .operands
                            .last_mut()
                            .context("missing PDF text argument")?;
                        *last = if op.operator == "TJ" {
                            Object::Array(vec![])
                        } else {
                            Object::string_literal("")
                        };
                    }
                }
                "Do" => {
                    let key = op
                        .operands
                        .first()
                        .context("missing XObject name")?
                        .as_name()?;
                    let obj = resource(doc, res, b"XObject", key)?;
                    let stream = doc.dereference(&obj)?.1.as_stream()?;
                    if stream.dict.get(b"Subtype")?.as_name()? == b"Form" {
                        let m = if let Ok(v) = stream.dict.get(b"Matrix") {
                            Matrix::read(doc.dereference(v)?.1.as_array()?)?
                        } else {
                            Matrix::ID
                        };
                        let mut inner = state;
                        inner.ctm = state.ctm.then(m);
                        let bounds = self.form_bounds(inner.ctm, doc, stream)?;
                        if bounds.t <= self.lo || bounds.y >= self.hi {
                            continue;
                        }
                        if bounds.y < self.lo || bounds.t > self.hi {
                            let src = stream.clone();
                            let child = src
                                .dict
                                .get(b"Resources")
                                .ok()
                                .map(|o| dict(doc, o))
                                .transpose()?
                                .unwrap_or_else(|| res.clone());
                            let filtered = self.filter(doc, &src, &child, inner, depth + 1)?;
                            let id = doc.add_object(filtered);
                            let mut name = format!("AexusSlice{}", id.0);
                            while xobjects.has(name.as_bytes()) {
                                name.push('x');
                            }
                            xobjects.set(name.as_bytes().to_vec(), id);
                            op.operands = vec![Object::Name(name.into_bytes())];
                        }
                    }
                }
                "BI" | "ID" | "EI" => return Err(anyhow!("inline image in a split stream")),
                "BDC" | "DP" => {
                    if let Some(v) = op.operands.get(1) {
                        let props = match v {
                            Object::Dictionary(d) => Some(d.clone()),
                            Object::Name(k) => {
                                Some(dict(doc, &resource(doc, res, b"Properties", k)?)?)
                            }
                            _ => None,
                        };
                        if props.is_some_and(|d| d.has(b"ActualText") || d.has(b"Alt")) {
                            return Err(anyhow!("marked replacement text spans paper bands"));
                        }
                    }
                }
                _ => (),
            }
            out.push(op);
        }
        ensure!(stack.is_empty(), "unbalanced PDF graphics state");
        resources.set("XObject", xobjects);
        let mut d = original.dict.clone();
        d.remove(b"Filter");
        d.remove(b"DecodeParms");
        d.set("Resources", resources);
        let mut s = Stream::new(d, Content { operations: out }.encode()?);
        s.compress()?;
        Ok(s)
    }
}

/// The source form remains in the PDF's native (rotated/cropped) coordinate space.
/// The surrounding display-space translations are projected back by Geometry.
pub(super) fn compose(
    doc: &mut Document,
    page: ObjectId,
    g: &Geometry,
    cuts: &[f64],
    height: f64,
    shift: impl Fn(f64) -> f64,
    theme: ThemePreset,
) -> Result<ObjectId> {
    let source = contents(doc, page)?;
    let resources = inherited(doc, page, b"Resources")?
        .map(|r| dict(doc, &r))
        .transpose()?
        .unwrap_or_default();
    let group = doc.get_dictionary(page)?.get(b"Group").ok().cloned();
    let source_box = g.native_bounds(Rect::new(0., 0., g.w, g.h))?;
    let full = g.native_bounds(Rect::new(0., 0., g.w, height))?;
    let [r, green, b] = rgb(theme_palette(theme).reader_paper_background);
    let mut ops = format!(
        "q {r} {green} {b} rg {} {} {} {} re f Q\n",
        full.x,
        full.y,
        full.w(),
        full.h()
    );
    let mut xobjects = Dictionary::new();
    let [_, _, c, d, _, _] = g.matrix();
    for (i, edge) in cuts.windows(2).enumerate() {
        let lo = edge[0];
        let hi = edge[1];
        if lo >= hi {
            continue;
        }
        let delta = shift((lo + hi) * 0.5);
        let mut src = if cuts.len() > 2 {
            Band { g, lo, hi }.filter(doc, &source, &resources, State::new(), 0)?
        } else {
            let mut s = source.clone();
            s.dict.set("Resources", resources.clone());
            s
        };
        src.dict.set("Type", "XObject");
        src.dict.set("Subtype", "Form");
        src.dict.set("BBox", source_box.array());
        if let Some(g) = group.clone() {
            src.dict.set("Group", g);
        } else if theme != ThemePreset::LightWhite {
            src.dict.set(
                "Group",
                dictionary! {"S"=>"Transparency","I"=>true,"CS"=>"DeviceRGB"},
            );
        }
        let id = doc.add_object(src);
        let name = format!("Band{i}");
        xobjects.set(name.as_bytes().to_vec(), id);
        let clip = g.native_bounds(Rect::new(0., lo + delta, g.w, hi + delta))?;
        let blend = if theme == ThemePreset::LightWhite {
            ""
        } else {
            "/PaperMultiply gs "
        };
        writeln!(
            ops,
            "q {} {} {} {} re W n {blend}1 0 0 1 {} {} cm /{name} Do Q",
            clip.x,
            clip.y,
            clip.w(),
            clip.h(),
            c * delta,
            d * delta
        )?;
    }
    let states = dictionary! {"PaperMultiply"=>dictionary!{"Type"=>"ExtGState","BM"=>"Multiply","ca"=>1,"CA"=>1}};
    let mut outer = Stream::new(
        dictionary! {"Type"=>"XObject","Subtype"=>"Form","BBox"=>full.array(),"Resources"=>dictionary!{"XObject"=>xobjects,"ExtGState"=>states}},
        ops.into_bytes(),
    );
    outer.compress()?;
    Ok(doc.add_object(outer))
}
