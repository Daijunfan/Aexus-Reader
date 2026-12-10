use super::*;

fn clipped_line(a: Point, b: Point, lo: f64, hi: f64) -> Option<(Point, Point)> {
    let dy = b.1 - a.1;
    if dy.abs() < 1e-9 {
        return (a.1 >= lo && a.1 <= hi).then_some((a, b));
    }
    let t0 = (lo - a.1) / dy;
    let t1 = (hi - a.1) / dy;
    let left = t0.min(t1).max(0.);
    let right = t0.max(t1).min(1.);
    if left > right {
        return None;
    }
    let point = |t: f64| (a.0 + (b.0 - a.0) * t, a.1 + dy * t);
    Some((point(left), point(right)))
}
fn raw_points(g: &Geometry, points: &[Point]) -> Object {
    nums(points.iter().flat_map(|p| {
        let (x, y) = g.native(*p);
        [x, y]
    }))
}
fn upright(doc: &Document, g: &Geometry, obj: &Object) -> Result<Vec<Point>> {
    let a = numbers(doc, obj)?;
    ensure!(a.len() % 2 == 0, "malformed PDF path");
    Ok(a.chunks_exact(2).map(|p| g.upright((p[0], p[1]))).collect())
}
fn clip_geometry(
    doc: &Document,
    g: &Geometry,
    d: &mut Dictionary,
    lo: f64,
    hi: f64,
) -> Result<bool> {
    if let Ok(obj) = d.get(b"L") {
        let p = upright(doc, g, obj)?;
        if p.len() == 2 {
            let Some((a, b)) = clipped_line(p[0], p[1], lo, hi) else {
                return Ok(false);
            };
            d.set("L", raw_points(g, &[a, b]));
            if let Ok(le) = d.get(b"LE") {
                let mut le = doc.dereference(le)?.1.as_array()?.clone();
                if le.len() == 2 {
                    if a != p[0] {
                        le[0] = "None".into();
                    }
                    if b != p[1] {
                        le[1] = "None".into();
                    }
                    d.set("LE", le);
                }
            }
        }
    }
    if let Ok(obj) = d.get(b"InkList") {
        let mut paths = Vec::new();
        for path in doc.dereference(obj)?.1.as_array()? {
            let p = upright(doc, g, path)?;
            if p.len() == 1 && p[0].1 >= lo && p[0].1 <= hi {
                paths.push(raw_points(g, &p));
                continue;
            }
            let mut run = Vec::new();
            for seg in p.windows(2) {
                if let Some((a, b)) = clipped_line(seg[0], seg[1], lo, hi) {
                    if run.last().copied() != Some(a) {
                        if !run.is_empty() {
                            paths.push(raw_points(g, &run));
                        }
                        run = vec![a];
                    }
                    run.push(b);
                } else if !run.is_empty() {
                    paths.push(raw_points(g, &run));
                    run.clear();
                }
            }
            if !run.is_empty() {
                paths.push(raw_points(g, &run));
            }
        }
        if paths.is_empty() {
            return Ok(false);
        }
        d.set("InkList", paths);
    }
    if let Ok(obj) = d.get(b"QuadPoints") {
        let points = upright(doc, g, obj)?;
        let mut quads = Vec::new();
        for q in points.chunks_exact(4) {
            let r = Rect::bounds(q)?;
            let y = lo.max(r.y);
            let t = hi.min(r.t);
            if t <= y {
                continue;
            }
            let rect = Rect::new(r.x, y, r.r, t);
            quads.extend(rect.corners());
        }
        if quads.is_empty() {
            return Ok(false);
        }
        d.set("QuadPoints", raw_points(g, &quads));
    }
    Ok(true)
}
fn clip_appearance(
    doc: &mut Document,
    d: &mut Dictionary,
    original: Rect,
    piece: Rect,
    dx: f64,
    dy: f64,
) -> Result<()> {
    let Ok(ap) = d.get(b"AP") else { return Ok(()) };
    let ap = doc.dereference(ap)?.1.as_dict()?;
    let Ok(n) = ap.get(b"N") else { return Ok(()) };
    let mut normal = n;
    let (_, object) = doc.dereference(n)?;
    if let Object::Dictionary(states) = object {
        let key = d.get(b"AS").and_then(Object::as_name).ok();
        let found = key
            .and_then(|key| states.get(key).ok())
            .or_else(|| states.iter().next().map(|(_, v)| v));
        let Some(state) = found else { return Ok(()) };
        normal = state;
    }
    let (id, object) = doc.dereference(normal)?;
    let s = object.as_stream()?.clone();
    let bbox = numbers(doc, s.dict.get(b"BBox")?)?;
    ensure!(bbox.len() == 4, "invalid PDF annotation appearance box");
    let transform = if let Ok(m) = s.dict.get(b"Matrix") {
        numbers(doc, m)?
    } else {
        vec![1., 0., 0., 1., 0., 0.]
    };
    ensure!(transform.len() == 6, "invalid annotation matrix");
    let m = &transform;
    let corners = Rect::new(bbox[0], bbox[1], bbox[2], bbox[3])
        .corners()
        .map(|(x, y)| (m[0] * x + m[2] * y + m[4], m[1] * x + m[3] * y + m[5]));
    let source = Rect::bounds(&corners)?;
    if source.w() <= 0. || source.h() <= 0. {
        return Ok(());
    }
    let sx = original.w() / source.w();
    let sy = original.h() / source.h();
    let tx = original.x - source.x * sx + dx;
    let ty = original.y - source.y * sy + dy;
    let clip = Rect::new(piece.x + dx, piece.y + dy, piece.r + dx, piece.t + dy);
    let source_id = id.unwrap_or_else(|| doc.add_object(s));
    let ops = format!(
        "q {} {} {} {} re W n {sx} 0 0 {sy} {tx} {ty} cm /Original Do Q",
        clip.x,
        clip.y,
        clip.w(),
        clip.h()
    )
    .into_bytes();
    let form=doc.add_object(Stream::new(dictionary!{"Type"=>"XObject","Subtype"=>"Form","BBox"=>clip.array(),"Resources"=>dictionary!{"XObject"=>dictionary!{"Original"=>source_id}}},ops));
    d.set("AP", dictionary! {"N"=>form});
    Ok(())
}
pub(super) fn pieces(
    doc: &mut Document,
    g: &Geometry,
    annotation: &Dictionary,
    b: Rect,
    cuts: &[f64],
    shift: impl Fn(f64) -> f64,
) -> Result<Vec<Dictionary>> {
    let kind = annotation
        .get(b"Subtype")
        .and_then(Object::as_name)
        .unwrap_or_default();
    let mut levels = vec![b.y, b.t];
    if !matches!(kind, b"Widget" | b"Popup" | b"Screen" | b"RichMedia") {
        levels.extend(
            cuts.iter()
                .copied()
                .filter(|y| *y > b.y + 0.001 && *y < b.t - 0.001),
        );
    }
    levels.sort_by(f64::total_cmp);
    levels.dedup();
    if levels.len() <= 2 {
        let mut d = annotation.clone();
        move_annot(doc, g, &mut d, shift((b.y + b.t) / 2.))?;
        return Ok(vec![d]);
    }
    let original = g.native_bounds(b)?;
    let mut out = Vec::new();
    for span in levels.windows(2) {
        let lo = span[0];
        let hi = span[1];
        let dy = shift((lo + hi) / 2.);
        let [_, _, c, e, _, _] = g.matrix();
        let mut d = annotation.clone();
        if !clip_geometry(doc, g, &mut d, lo, hi)? {
            continue;
        }
        let piece = g.native_bounds(Rect::new(b.x, lo, b.r, hi))?;
        d.set("Rect", piece.array());
        clip_appearance(doc, &mut d, original, piece, c * dy, e * dy)?;
        move_annot(doc, g, &mut d, dy)?;
        if !out.is_empty() {
            d.remove(b"Popup");
            if let Ok(name) = d.get(b"NM").and_then(Object::as_str) {
                let mut bytes = name.to_vec();
                let suffix = format!("-slice-{}", out.len());
                if bytes.starts_with(&[0xfe, 0xff]) {
                    bytes.extend(suffix.encode_utf16().flat_map(u16::to_be_bytes));
                } else {
                    bytes.extend(suffix.bytes());
                }
                d.set(
                    "NM",
                    Object::String(bytes, lopdf::StringFormat::Hexadecimal),
                );
            }
        }
        out.push(d);
    }
    Ok(out)
}
