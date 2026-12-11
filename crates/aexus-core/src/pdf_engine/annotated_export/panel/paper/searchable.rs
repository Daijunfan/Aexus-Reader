use super::*;
use pdfium_render::prelude::PdfPageText;
use std::fmt::Write as _;

pub(super) struct Letter {
    ch: char,
    origin: Option<Point>,
    axis: Point,
    up: Point,
    size: f64,
    bounds: Option<Rect>,
}
pub(super) fn capture(text: &PdfPageText<'_>) -> Vec<Letter> {
    text.chars()
        .iter()
        .filter_map(|ch| {
            let c = ch.unicode_char()?;
            let origin = ch
                .origin()
                .ok()
                .map(|(x, y)| (f64::from(x.value), f64::from(y.value)));
            let raw = ch.matrix().ok();
            let axis = raw
                .as_ref()
                .map(|m| (f64::from(m.a()), f64::from(m.b())))
                .unwrap_or((1., 0.));
            let up = raw
                .as_ref()
                .map(|m| (f64::from(m.c()), f64::from(m.d())))
                .unwrap_or((0., 1.));
            let size = f64::from(ch.unscaled_font_size().value) * up.0.hypot(up.1);
            let bounds = ch
                .tight_bounds()
                .or_else(|_| ch.loose_bounds())
                .ok()
                .map(|r| {
                    Rect::new(
                        f64::from(r.left().value),
                        f64::from(r.bottom().value),
                        f64::from(r.right().value),
                        f64::from(r.top().value),
                    )
                });
            Some(Letter {
                ch: c,
                origin,
                axis,
                up,
                size,
                bounds,
            })
        })
        .collect()
}
fn unit(p: Point, default: Point) -> Point {
    let length = p.0.hypot(p.1);
    if length > 0.00001 && length.is_finite() {
        (p.0 / length, p.1 / length)
    } else {
        default
    }
}
fn sub(p: Point, q: Point) -> Point {
    (p.0 - q.0, p.1 - q.1)
}
fn dot(p: Point, q: Point) -> f64 {
    p.0 * q.0 + p.1 * q.1
}
fn axis(g: &Geometry, vector: Point, default: Point) -> Point {
    unit(sub(g.upright(vector), g.upright((0., 0.))), default)
}
struct Run {
    text: String,
    origin: Point,
    last: Point,
    base: Point,
    up: Point,
    size: f64,
    strip: f64,
    extent: f64,
    left: f64,
}
impl Run {
    fn compatible(&self, origin: Point, base: Point, up: Point, size: f64, strip: f64) -> bool {
        let delta = sub(origin, self.last);
        // Keep actual source whitespace. Separate unrelated columns and line changes,
        // without treating the side bearings between normal glyphs as word spaces.
        let scale = size.max(self.size);
        let baseline_delta = (delta.0 * self.base.1 - delta.1 * self.base.0).abs();
        let flow = dot(delta, self.base);
        (self.strip - strip).abs() < 0.0001
            && dot(base, self.base) > 0.995
            && dot(up, self.up) > 0.995
            && baseline_delta < (0.30 * scale).max(0.8)
            && flow.abs() <= 4. * scale
            && (self.size - size).abs() < 0.35 * scale
    }
    fn finish(self, c: &mut Canvas) -> Result<()> {
        if self.text.trim().is_empty() {
            return Ok(());
        }
        let w = text_width(&self.text, self.size, Face::Regular);
        if w <= 0. {
            return Ok(());
        }
        let direction = if dot(sub(self.last, self.origin), self.base) < -0.35 * self.size {
            -1.
        } else {
            1.
        };
        let extent = if direction < 0. {
            -self.left
        } else {
            self.extent
        };
        let sx = direction * (extent / w).clamp(0.02, 50.);
        c.ops.push_str("/Span << /ActualText <FEFF");
        for u in self.text.encode_utf16() {
            write!(c.ops, "{u:04X}")?;
        }
        c.ops.push_str("> >> BDC\n");
        writeln!(
            c.ops,
            "q {} {} {} {} {} {} cm",
            self.base.0 * sx,
            self.base.1 * sx,
            self.up.0,
            self.up.1,
            self.origin.0,
            self.origin.1 + self.strip
        )?;
        // One text run per line/slice. Homogeneous text is a single Tj with its
        // ordinary advances; readers which ignore ActualText still see whole words.
        c.text(0., 0., self.size, &self.text);
        c.ops.push_str("Q\nEMC\n");
        Ok(())
    }
}
pub(super) fn draw(
    c: &mut Canvas,
    letters: Vec<Letter>,
    g: &Geometry,
    shift: impl Fn(f64) -> f64,
) -> Result<()> {
    let mut run: Option<Run> = None;
    let mut gap = String::new();
    let flush = |run: &mut Option<Run>, c: &mut Canvas, gap: &mut String| -> Result<()> {
        if let Some(mut old) = run.take() {
            old.text.push_str(gap);
            old.finish(c)?;
        }
        gap.clear();
        Ok(())
    };
    c.ops.push_str("q BT 3 Tr ET\n");
    for letter in letters {
        if matches!(letter.ch, '\r' | '\n' | '\u{2028}' | '\u{2029}') {
            flush(&mut run, c, &mut gap)?;
            continue;
        }
        if letter.ch.is_whitespace() {
            gap.push(if letter.ch == '\t' { ' ' } else { letter.ch });
            continue;
        }
        if letter.ch.is_control() {
            continue;
        }
        let Some(raw) = letter.bounds else {
            continue;
        };
        let box_ = Rect::bounds(&raw.corners().map(|p| g.upright(p)))?;
        if box_.r <= 0. || box_.x >= g.w || box_.t <= 0. || box_.y >= g.h {
            flush(&mut run, c, &mut gap)?;
            continue;
        }
        let o = letter
            .origin
            .map(|p| g.upright(p))
            .filter(|p| p.0.is_finite() && p.1.is_finite())
            .unwrap_or((box_.x, box_.y));
        let base = axis(g, letter.axis, (1., 0.));
        let up = axis(g, letter.up, (-base.1, base.0));
        let size = if letter.size.is_finite() && letter.size > 0.01 {
            letter.size
        } else {
            box_.h().max(1.)
        };
        let strip = shift((box_.y + box_.t) * 0.5);
        if run
            .as_ref()
            .is_some_and(|r| !r.compatible(o, base, up, size, strip))
        {
            flush(&mut run, c, &mut gap)?;
        }
        let current = run.get_or_insert_with(|| Run {
            text: String::new(),
            origin: o,
            last: o,
            base,
            up,
            size,
            strip,
            extent: 0.,
            left: 0.,
        });
        current.text.push_str(&gap);
        gap.clear();
        current.text.push(letter.ch);
        let trailing = box_
            .corners()
            .iter()
            .map(|&p| dot(sub(p, current.origin), current.base))
            .fold(0., f64::max);
        current.left = current.left.min(
            box_.corners()
                .iter()
                .map(|&p| dot(sub(p, current.origin), current.base))
                .fold(0., f64::min),
        );
        current.extent = current
            .extent
            .max(trailing)
            .max(dot(sub(o, current.origin), current.base) + 0.2 * size);
        current.last = o;
    }
    flush(&mut run, c, &mut gap)?;
    c.ops.push_str("Q\n");
    Ok(())
}
