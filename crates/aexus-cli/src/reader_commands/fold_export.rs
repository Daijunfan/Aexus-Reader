use super::*;
use aexus_core::pdf_engine::{self as pdf, PdfExportMode, PdfExportOptions};
use anyhow::{ensure, Context};
use lopdf::{dictionary, Document, Object, ObjectId, Stream};
use rusqlite::params;
use serde_json::Value;
use std::{
    collections::{BTreeMap, HashMap},
    fs,
    io::Write,
    path::{Path, PathBuf},
};
use tempfile::NamedTempFile;

#[derive(clap::Args)]
pub(super) struct Args {
    document: String,
    fold: Option<uuid::Uuid>,
    #[arg(long, short = 'o', alias = "output")]
    out: PathBuf,
    #[arg(long,short='s',aliases=["studyset-id","study-set"])]
    studyset: Option<String>,
    #[arg(long, default_value_t = 2.)]
    scale: f64,
}

#[derive(Clone)]
struct Geometry {
    width: f64,
    height: f64,
    offset: f64,
    extent: f64,
    rotation: i64,
    media: [f64; 4],
    crop: [f64; 4],
}
fn inherited(doc: &Document, mut id: ObjectId, key: &[u8]) -> Result<Option<Object>> {
    let mut visited = HashSet::new();
    while visited.insert(id) {
        let d = doc.get_dictionary(id)?;
        if let Ok(v) = d.get(key) {
            return Ok(Some(doc.dereference(v)?.1.clone()));
        }
        let Ok(parent) = d.get(b"Parent") else {
            return Ok(None);
        };
        id = parent.as_reference()?;
    }
    Err(anyhow!("Cycle in PDF page tree"))
}
fn box_points(doc: &Document, value: Object) -> Result<[f64; 4]> {
    let v = value.as_array()?;
    ensure!(v.len() == 4, "Invalid page box");
    let mut a = [0.; 4];
    for (p, obj) in a.iter_mut().zip(v) {
        *p = f64::from(doc.dereference(obj)?.1.as_float()?);
    }
    ensure!(a.iter().all(|n| n.is_finite()), "Non-finite PDF page box");
    Ok([
        a[0].min(a[2]),
        a[1].min(a[3]),
        a[0].max(a[2]),
        a[1].max(a[3]),
    ])
}
impl Geometry {
    fn read(doc: &Document, id: ObjectId) -> Result<Self> {
        let m = box_points(
            doc,
            inherited(doc, id, b"MediaBox")?.context("Missing MediaBox")?,
        )?;
        let c = inherited(doc, id, b"CropBox")?
            .map(|o| box_points(doc, o))
            .transpose()?
            .unwrap_or(m);
        let c = [
            c[0].max(m[0]),
            c[1].max(m[1]),
            c[2].min(m[2]),
            c[3].min(m[3]),
        ];
        let rotation = inherited(doc, id, b"Rotate")?
            .map(|v| v.as_i64())
            .transpose()?
            .unwrap_or(0)
            .rem_euclid(360);
        let (w, h) = (c[2] - c[0], c[3] - c[1]);
        let (width, height, offset, extent) = match rotation {
            0 => (w, h, m[3] - c[3], m[3] - m[1]),
            90 => (h, w, c[0] - m[0], m[2] - m[0]),
            180 => (w, h, c[1] - m[1], m[3] - m[1]),
            270 => (h, w, m[2] - c[2], m[2] - m[0]),
            _ => return Err(anyhow!("Unsupported PDF rotation {rotation}")),
        };
        ensure!(width > 0. && height > 0. && extent > 0., "Empty crop box");
        Ok(Self {
            width,
            height,
            offset,
            extent,
            rotation,
            media: m,
            crop: c,
        })
    }
    fn note_y(&self, raw: &Value) -> f64 {
        let p = &raw["anchor"];
        if let Some((x, y)) = p["x"].as_f64().zip(p["y"].as_f64()) {
            let m = self.media;
            let c = self.crop;
            let px = m[0] + x * (m[2] - m[0]);
            let py = m[1] + y * (m[3] - m[1]);
            return (match self.rotation {
                90 => px - c[0],
                180 => py - c[1],
                270 => c[2] - px,
                _ => c[3] - py,
            })
            .clamp(0., self.height);
        }
        raw["anchorY"].as_f64().unwrap_or(0.).clamp(0., 1.) * self.height
    }
}

struct Page {
    orig: i32,
    geometry: Geometry,
    bands: Vec<(f64, f64)>,
    height: f64,
}
fn plan(doc: &Document, folds: &[PdfReadingFold], selected: bool) -> Result<Vec<Page>> {
    let mut map = BTreeMap::<i32, Vec<(f64, f64)>>::new();
    for f in folds {
        for b in &f.bands {
            if b.from >= 0. && b.to <= 1. && b.from < b.to {
                map.entry(b.page_index).or_default().push((b.from, b.to));
            }
        }
    }
    let mut result = Vec::new();
    for (page, id) in doc.get_pages() {
        let orig = i32::try_from(page - 1)?;
        let g = Geometry::read(doc, id)?;
        let mut parts = map.remove(&orig).unwrap_or_default();
        parts.sort_by(|a, b| a.0.total_cmp(&b.0));
        let mut union = Vec::<(f64, f64)>::new();
        for (start, end) in parts {
            let a = (start * g.extent - g.offset).clamp(0., g.height);
            let b = (end * g.extent - g.offset).clamp(0., g.height);
            if b - a <= 1e-5 {
                continue;
            }
            if let Some(last) = union.last_mut() {
                if a <= last.1 {
                    last.1 = last.1.max(b);
                    continue;
                }
            }
            union.push((a, b));
        }
        let bands = if selected {
            union
        } else {
            let mut from = 0.;
            let mut keep = Vec::new();
            for (a, b) in union {
                if a > from {
                    keep.push((from, a));
                }
                from = b;
            }
            if from < g.height {
                keep.push((from, g.height));
            }
            keep
        };
        let height = bands.iter().map(|(a, b)| b - a).sum();
        if height > 1e-5 {
            result.push(Page {
                orig,
                geometry: g,
                bands,
                height,
            });
        }
    }
    ensure!(!result.is_empty(), "No source region remains for export");
    Ok(result)
}

fn layer_options(mode: PdfExportMode) -> PdfExportOptions {
    PdfExportOptions {
        mode,
        margin_column: false,
        include_popup_notes: false,
        ..Default::default()
    }
}

fn copy_snapshot(
    source: &AexusDatabase,
    tmp: &AexusDatabase,
    doc: &AexusDocument,
    study: Option<&StudySet>,
) -> Result<Vec<Value>> {
    let sid = study.map_or("", |s| s.id.as_str());
    tmp.with_conn(|conn|{
        conn.execute("ATTACH DATABASE ?1 AS original",[source.db_path.to_str().context("Invalid database pathname")?])?;
        let tx=conn.transaction()?;
        let live:String=tx.query_row("SELECT payload_json FROM original.documents WHERE id=?1 AND is_trashed=0",[&doc.id],|r|r.get(0))?;
        let live:AexusDocument=serde_json::from_str(&live)?;
        ensure!(live.file_path==doc.file_path && live.virtual_pdf==doc.virtual_pdf && live.pdf_reading_folds==doc.pdf_reading_folds,"PDF or folds changed; retry export");
        if let Some(study)=study {
            let raw:String=tx.query_row("SELECT payload_json FROM original.study_sets WHERE id=?1 AND is_trashed=0",[sid],|r|r.get(0))?;
            let latest:StudySet=serde_json::from_str(&raw)?;
            ensure!(latest.document_ids.contains(&doc.id)&&latest.ink_layers_by_document==study.ink_layers_by_document,"Study changed; retry export");
        }
        for (table,columns) in [
            ("excerpts","id,study_set_id,document_id,page_index,color_index,created_at,payload_json"),
            ("page_annotations","id,study_set_id,document_id,page_index,created_at,payload_json")]{
            let sql=format!("INSERT INTO {table} ({columns}) SELECT {columns} FROM original.{table} WHERE study_set_id=?1 AND document_id=?2");
            tx.execute(&sql,params![sid,doc.id])?;
        }
        let cols="id,study_set_id,parent_id,sort_order,x,y,width,height,updated_at,payload_json";
        if study.is_some(){tx.execute(&format!("INSERT INTO mindmap_nodes ({cols}) SELECT {cols} FROM original.mindmap_nodes WHERE study_set_id=?1"),[sid])?;}
        let notes={
            let mut q=tx.prepare("SELECT payload_json FROM original.pdf_extended_notes WHERE study_set_id=?1 AND document_id=?2 AND payload_json IS NOT NULL ORDER BY page_index,rowid")?;
            let mut result=Vec::new();for s in q.query_map(params![sid,doc.id],|r|r.get::<_,String>(0))?{result.push(serde_json::from_str(&s?)?);}result
        };
        tx.commit()?;conn.execute_batch("DETACH DATABASE original")?;Ok(notes)
    })
}

// The searchable layer has no painted glyphs. Each used character has a real
// advance and an explicit UTF-16 mapping, including supplementary characters.
fn text_font(
    doc: &mut Document,
    letters: &[char],
    index: usize,
    blank: ObjectId,
) -> Result<ObjectId> {
    use std::fmt::Write as _;
    let mut chars = lopdf::Dictionary::new();
    let mut names = vec![Object::Integer(1)];
    let mut cmap=format!("/CIDInit /ProcSet findresource begin\n12 dict begin\nbegincmap\n/CIDSystemInfo << /Registry (Aexus) /Ordering (Fold) /Supplement 0 >> def\n/CMapName /Fold{index} def\n/CMapType 2 def\n1 begincodespacerange\n<00> <FF>\nendcodespacerange\n");
    for (chunk_no, chunk) in letters.chunks(100).enumerate() {
        writeln!(cmap, "{} beginbfchar", chunk.len())?;
        for (j, ch) in chunk.iter().enumerate() {
            let code = chunk_no * 100 + j + 1;
            let name = format!("g{code}").into_bytes();
            chars.set(name.clone(), blank);
            names.push(Object::Name(name));
            write!(cmap, "<{code:02X}> <")?;
            for u in ch.encode_utf16(&mut [0; 2]) {
                write!(cmap, "{u:04X}")?;
            }
            cmap.push_str(">\n");
        }
        cmap.push_str("endbfchar\n");
    }
    cmap.push_str("endcmap\nCMapName currentdict /CMap defineresource pop\nend\nend\n");
    let map = doc.add_object(Stream::new(dictionary! {}, cmap.into_bytes()));
    Ok(doc.add_object(dictionary!{"Type"=>"Font","Subtype"=>"Type3","Name"=>format!("Fold{index}").as_str(),
        "FontBBox"=>vec![0.into(),0.into(),1000.into(),1000.into()],"FontMatrix"=>vec![0.001.into(),0.into(),0.into(),0.001.into(),0.into(),0.into()],
        "FirstChar"=>1,"LastChar"=>i64::try_from(letters.len())?,"Widths"=>vec![Object::Integer(1000);letters.len()],
        "CharProcs"=>chars,"Resources"=>dictionary!{},"Encoding"=>dictionary!{"Type"=>"Encoding","Differences"=>names},"ToUnicode"=>map}))
}

fn retained_text(
    doc: &mut Document,
    page: &Page,
    source: &Path,
    ops: &mut String,
) -> Result<lopdf::Dictionary> {
    use std::fmt::Write as _;
    let mut fonts = lopdf::Dictionary::new();
    let mut alphabet = Vec::new();
    let mut lookup = HashMap::new();
    let contains = |s: &pdf::PdfTextSpan| {
        let a = s.y * page.geometry.height;
        let b = (s.y + s.height) * page.geometry.height;
        s.x >= 0.
            && s.x + s.width <= 1.000001
            && page
                .bands
                .iter()
                .any(|&(lo, hi)| a >= lo - 1e-5 && b <= hi + 1e-5)
    };
    let all = pdf::extract_pdf_page_spans(source, page.orig)?;
    let partial = all.iter().any(|s| {
        !contains(s)
            && page.bands.iter().any(|&(a, b)| {
                s.y * page.geometry.height < b && (s.y + s.height) * page.geometry.height > a
            })
    });
    let mut spans = all.into_iter().filter(&contains).collect::<Vec<_>>();
    if partial {
        let lines = spans
            .iter()
            .map(|s| (s.x, s.y, s.x + s.width, s.y + s.height))
            .collect::<Vec<_>>();
        for glyph in pdf::extract_pdf_page_glyphs(source, page.orig)? {
            let x = glyph.x + glyph.width / 2.;
            let y = glyph.y + glyph.height / 2.;
            if contains(&glyph)
                && !lines
                    .iter()
                    .any(|&(l, t, r, b)| x >= l && x <= r && y >= t && y <= b)
            {
                spans.push(glyph);
            }
        }
        spans.sort_by(|a, b| a.y.total_cmp(&b.y).then(a.x.total_cmp(&b.x)));
    }
    for s in spans {
        let top = s.y * page.geometry.height;
        let bottom = (s.y + s.height) * page.geometry.height;
        if s.x < 0. || s.x + s.width > 1.000001 || bottom <= top || s.width <= 0. {
            continue;
        }
        let mut offset = 0.;
        let mut placement = None;
        for &(a, b) in &page.bands {
            if top >= a - 1e-5 && bottom <= b + 1e-5 {
                placement = Some(page.height - offset - (bottom - a));
                break;
            }
            offset += b - a;
        }
        let Some(y) = placement else {
            continue;
        };
        let chars = s
            .text
            .chars()
            .filter(|ch| !ch.is_control())
            .collect::<Vec<_>>();
        if chars.is_empty() {
            continue;
        }
        let advance = s.width * page.geometry.width / chars.len() as f64;
        let x = s.x * page.geometry.width;
        ops.push_str("/Span << /ActualText <FEFF");
        for c in &chars {
            for u in c.encode_utf16(&mut [0; 2]) {
                write!(ops, "{u:04X}")?;
            }
        }
        writeln!(
            ops,
            "> >> BDC\nBT 3 Tr {advance} 0 0 {} {x} {y} Tm",
            bottom - top
        )?;
        let mut last = None;
        for c in chars {
            let ix = *lookup.entry(c).or_insert_with(|| {
                let i = alphabet.len();
                alphabet.push(c);
                i
            });
            let font = ix / 250;
            if Some(font) != last {
                if last.is_some() {
                    ops.push_str("> Tj\n");
                }
                write!(ops, "/T{font} 1 Tf <")?;
                last = Some(font);
            }
            write!(ops, "{:02X}", ix % 250 + 1)?;
        }
        ops.push_str("> Tj ET\nEMC\n");
    }
    if !alphabet.is_empty() {
        let blank = doc.add_object(Stream::new(
            dictionary! {},
            b"1000 0 0 0 1000 1000 d1\n".to_vec(),
        ));
        for (i, letters) in alphabet.chunks(250).enumerate() {
            fonts.set(
                format!("T{i}").into_bytes(),
                text_font(doc, letters, i, blank)?,
            );
        }
    }
    Ok(fonts)
}

fn set_image_page(
    doc: &mut Document,
    id: ObjectId,
    page: &Page,
    source: &Path,
    scale: f64,
) -> Result<()> {
    let (w, h) = (page.geometry.width, page.geometry.height);
    let tile = pdf::render_pdf_page_png(source, page.orig, scale as f32, false, None)?;
    let whole =
        image::load_from_memory(&aexus_mind::decode_resource(&tile.png_base64)?)?.into_rgb8();
    let stride = whole.width() as usize * 3;
    let mut bytes = Vec::new();
    for &(a, b) in &page.bands {
        let top = (a / h * f64::from(whole.height()))
            .round()
            .clamp(0., f64::from(whole.height() - 1)) as usize;
        let bottom = (b / h * f64::from(whole.height()))
            .round()
            .clamp((top + 1) as f64, f64::from(whole.height())) as usize;
        bytes.extend_from_slice(&whole.as_raw()[top * stride..bottom * stride]);
    }
    let rows = bytes.len() / stride;
    let mut image = Stream::new(
        dictionary! {"Type"=>"XObject","Subtype"=>"Image","Width"=>i64::from(whole.width()),"Height"=>i64::try_from(rows)?,
        "ColorSpace"=>"DeviceRGB","BitsPerComponent"=>8},
        bytes,
    );
    image.compress()?;
    let image = doc.add_object(image);
    let mut ops = format!("q {w} 0 0 {} 0 0 cm /Slice Do Q\n", page.height);
    let fonts = retained_text(doc, page, source, &mut ops)?;
    let stream = doc.add_object(Stream::new(dictionary! {}, ops.into_bytes()));
    let parent = doc.get_dictionary(id)?.get(b"Parent")?.clone();
    // Keep only pixels in the selected bands. References to excluded source content
    // must not survive in the searchable PDF or its resource dictionaries.
    let rect = vec![
        0.into(),
        0.into(),
        Object::Real(w as f32),
        Object::Real(page.height as f32),
    ];
    doc.objects.insert(id,dictionary!{"Type"=>"Page","Parent"=>parent,"MediaBox"=>rect.clone(),"CropBox"=>rect,"Rotate"=>0,
        "Contents"=>stream,"Resources"=>dictionary!{"XObject"=>dictionary!{"Slice"=>image},"Font"=>fonts}}.into());
    Ok(())
}

fn copy_image(original: &AexusDatabase, stage: &AexusDatabase, raw: &str) -> Result<String> {
    let root = fs::canonicalize(original.storage_root())?;
    let p = Path::new(raw);
    let source = if p.is_absolute() {
        p.to_path_buf()
    } else if p.starts_with("Media") || p.starts_with("ManagedDocuments") {
        root.join(p)
    } else {
        root.join("Media").join(p)
    };
    let source = fs::canonicalize(source)?;
    ensure!(
        source.starts_with(root.join("Media")) || source.starts_with(root.join("ManagedDocuments")),
        "note image outside library"
    );
    let dst = stage
        .media_dir()
        .join(format!("fold-{}", uuid::Uuid::new_v4()));
    fs::copy(&source, &dst)?;
    Ok(dst.to_string_lossy().into_owned())
}

fn retain_notes(
    original: &AexusDatabase,
    stage: &AexusDatabase,
    doc: &str,
    sid: &str,
    pages: &[Page],
    notes: Vec<Value>,
) -> Result<usize> {
    let index = pages
        .iter()
        .enumerate()
        .map(|(i, p)| (p.orig, (i, p)))
        .collect::<HashMap<_, _>>();
    let mut count = 0;
    let mut assets = HashMap::<String, String>::new();
    for mut note in notes {
        let Some((i, p)) = note["pageIndex"]
            .as_i64()
            .and_then(|n| i32::try_from(n).ok())
            .and_then(|n| index.get(&n))
        else {
            continue;
        };
        let y = p.geometry.note_y(&note);
        let mut prefix = 0.;
        let mut placed = None;
        for &(a, b) in &p.bands {
            if y >= a - 1e-5 && y <= b + 1e-5 {
                placed = Some((prefix + (y - a).clamp(0., b - a)) / p.height);
                break;
            }
            prefix += b - a;
        }
        let Some(anchor) = placed else {
            continue;
        };
        if let Some(obj) = note.as_object_mut() {
            obj.remove("anchor");
        }
        note["anchorY"] = anchor.into();
        note["pageIndex"] = (*i).into();
        for block in note
            .get_mut("blocks")
            .and_then(Value::as_array_mut)
            .into_iter()
            .flatten()
        {
            if let Some(raw) = block["imagePath"].as_str().map(str::to_owned) {
                if !assets.contains_key(&raw) {
                    assets.insert(raw.clone(), copy_image(original, stage, &raw)?);
                }
                block["imagePath"] = assets[&raw].clone().into();
            }
        }
        let id = note["id"].as_str().context("Unidentified paper note")?;
        let rev = note["revision"].as_i64().unwrap_or(0);
        stage.with_conn(|c|{c.execute("INSERT INTO pdf_extended_notes(id,document_id,study_set_id,page_index,revision,payload_json) VALUES(?1,?2,?3,?4,?5,?6)",params![id,doc,sid,*i as i64,rev,note.to_string()])?;Ok(())})?;
        count += 1;
    }
    Ok(count)
}

fn png_pixels(points: f64, scale: f64) -> Result<u32> {
    let pixels = (points * scale).ceil();
    ensure!(
        pixels.is_finite() && pixels >= 1. && pixels <= f64::from(i32::MAX),
        "Folded PNG dimension too large"
    );
    Ok(pixels as u32)
}
fn write_png(file: &mut fs::File, source: &Path, scale: f64) -> Result<(u32, u32)> {
    let pdf = Document::load(source)?;
    let mut sizes = Vec::new();
    let mut width = 0;
    let mut height = 0u32;
    for (_, id) in pdf.get_pages() {
        let g = Geometry::read(&pdf, id)?;
        let w = png_pixels(g.width, scale)?;
        let h = png_pixels(g.height, scale)?;
        ensure!(w <= 32768, "Folded PNG width exceeds 32768 pixels");
        height = height.checked_add(h).context("PNG height overflow")?;
        ensure!(
            height <= i32::MAX as u32,
            "Folded PNG height exceeds supported range"
        );
        width = width.max(w);
        sizes.push((w, h));
    }
    let mut enc = png::Encoder::new(file, width, height);
    enc.set_color(png::ColorType::Rgb);
    enc.set_depth(png::BitDepth::Eight);
    let mut writer = enc.write_header()?;
    {
        let mut stream = writer.stream_writer()?;
        let mut row = vec![255; width as usize * 3];
        for (i, (w, h)) in sizes.into_iter().enumerate() {
            let tile =
                pdf::render_pdf_page_png(source, i32::try_from(i)?, scale as f32, false, None)?;
            let image = image::load_from_memory(&aexus_mind::decode_resource(&tile.png_base64)?)?
                .into_rgb8();
            let start = ((width - w) / 2) as usize * 3;
            row.fill(255);
            let xs = (0..w)
                .map(|x| {
                    let sx = ((f64::from(x) + 0.5) * f64::from(image.width()) / f64::from(w) - 0.5)
                        .clamp(0., f64::from(image.width() - 1));
                    (sx.floor() as u32, sx.ceil() as u32, sx.fract())
                })
                .collect::<Vec<_>>();
            for y in 0..h {
                if w == image.width() && h == image.height() {
                    let n = w as usize * 3;
                    let offset = y as usize * n;
                    row[start..start + n].copy_from_slice(&image.as_raw()[offset..offset + n]);
                } else {
                    let sy = ((f64::from(y) + 0.5) * f64::from(image.height()) / f64::from(h)
                        - 0.5)
                        .clamp(0., f64::from(image.height() - 1));
                    let (y0, y1, fy) = (sy.floor() as u32, sy.ceil() as u32, sy.fract());
                    for (x, &(x0, x1, fx)) in xs.iter().enumerate() {
                        let (a, b, c, d) = (
                            image.get_pixel(x0, y0),
                            image.get_pixel(x1, y0),
                            image.get_pixel(x0, y1),
                            image.get_pixel(x1, y1),
                        );
                        for k in 0..3 {
                            let u = (1. - fx) * f64::from(a[k]) + fx * f64::from(b[k]);
                            let v = (1. - fx) * f64::from(c[k]) + fx * f64::from(d[k]);
                            row[start + x * 3 + k] = ((1. - fy) * u + fy * v).round() as u8;
                        }
                    }
                }
                stream.write_all(&row)?;
            }
        }
        stream.finish()?;
    }
    writer.finish()?;
    Ok((width, height))
}

fn destination(db: &AexusDatabase, out: &Path) -> Result<PathBuf> {
    let abs = std::path::absolute(out)?;
    let parent = abs.parent().context("Missing output directory")?;
    fs::create_dir_all(parent)?;
    if let Ok(meta) = fs::symlink_metadata(&abs) {
        ensure!(
            meta.is_file() && !meta.file_type().is_symlink(),
            "Output must be a regular file"
        );
        let canonical = fs::canonicalize(&abs)?;
        let root = fs::canonicalize(db.storage_root())?;
        ensure!(
            !canonical.starts_with(root.join("Media"))
                && !canonical.starts_with(root.join("ManagedDocuments")),
            "Cannot overwrite library assets"
        );
        let mut protected = vec![db.db_path.clone()];
        for suffix in ["-wal", "-shm", "-journal"] {
            let mut x = db.db_path.as_os_str().to_owned();
            x.push(suffix);
            protected.push(PathBuf::from(x));
        }
        for d in db.list_documents(true)? {
            for f in std::iter::once(d.file_path).chain(d.original_file_path) {
                let p = PathBuf::from(f);
                protected.push(if p.is_absolute() { p } else { root.join(p) });
            }
        }
        for p in protected {
            if let Ok(source) = fs::canonicalize(p) {
                ensure!(
                    canonical != source,
                    "Output would replace an input or database"
                );
            }
        }
    }
    Ok(abs)
}

pub(super) fn run(db: &AexusDatabase, out: &Output, args: Args) -> Result<()> {
    let ext = args
        .out
        .extension()
        .and_then(|s| s.to_str())
        .unwrap_or("")
        .to_ascii_lowercase();
    ensure!(
        matches!(ext.as_str(), "pdf" | "png"),
        "Select .pdf or .png as output"
    );
    ensure!(
        args.scale.is_finite() && args.scale > 0. && (args.scale as f32).is_finite(),
        "Scale must be positive and finite"
    );
    let doc = document(db, &args.document, false)?;
    ensure!(doc.format == DocumentFormat::Pdf, "Folds require a PDF");
    let study = args
        .studyset
        .as_deref()
        .map(|id| study_set(db, id, false))
        .transpose()?;
    if let Some(s) = &study {
        ensure!(
            s.document_ids.contains(&doc.id),
            "Study does not contain this document"
        );
    }
    let sid = study.as_ref().map(|s| s.id.as_str());
    let saved = doc.pdf_reading_folds.as_deref().unwrap_or_default();
    let folds = if let Some(id) = args.fold {
        std::slice::from_ref(
            saved
                .iter()
                .find(|f| uuid::Uuid::parse_str(&f.id).ok() == Some(id))
                .context("Selected fold not found")?,
        )
    } else {
        saved
    };
    let dest = destination(db, &args.out)?;
    let dir = tempfile::tempdir()?;
    let stage = AexusDatabase::open(dir.path().join("reader.sqlite"))?;
    let source = dir.path().join("original.pdf");
    pdf::export_document_pdf(
        db,
        Some(&doc.id),
        sid,
        &source,
        &layer_options(PdfExportMode::Source),
    )?;
    let plans = plan(&Document::load(&source)?, folds, args.fold.is_some())?;
    let mut copy = doc.clone();
    copy.file_path = source.to_string_lossy().into_owned();
    copy.virtual_pdf = None;
    copy.original_file_path = None;
    stage.upsert_document(&copy)?;
    if let Some(s) = &study {
        stage.upsert_study_set(s)?;
    }
    let notes = copy_snapshot(db, &stage, &doc, study.as_ref())?;

    let annotated = dir.path().join("marked.pdf");
    pdf::export_document_pdf(
        &stage,
        Some(&doc.id),
        sid,
        &annotated,
        &layer_options(PdfExportMode::Flattened),
    )?;
    let mut pdf_doc = Document::load(&annotated)?;
    let ids = pdf_doc.get_pages();
    ensure!(
        ids.len() == Document::load(&source)?.get_pages().len(),
        "Annotation export changed source pagination"
    );
    let page_tree = pdf_doc.new_object_id();
    let mut kids = Vec::new();
    for p in &plans {
        let id = *ids
            .get(&(p.orig as u32 + 1))
            .context("Missing marked PDF page")?;
        if p.geometry.crop != p.geometry.media
            || p.bands.len() != 1
            || p.bands[0].0 > 1e-5
            || (p.bands[0].1 - p.geometry.height).abs() > 1e-5
        {
            set_image_page(&mut pdf_doc, id, p, &annotated, args.scale)?;
        }
        let mut d = dictionary! {"Type"=>"Page","Parent"=>page_tree};
        for key in [b"Resources".as_slice(), b"MediaBox", b"CropBox", b"Rotate"] {
            if let Some(value) = inherited(&pdf_doc, id, key)? {
                d.set(key.to_vec(), value);
            }
        }
        for key in [b"Contents".as_slice(), b"Group", b"UserUnit"] {
            if let Ok(value) = pdf_doc.get_dictionary(id)?.get(key) {
                d.set(key.to_vec(), value.clone());
            }
        }
        pdf_doc.objects.insert(id, d.into());
        kids.push(Object::Reference(id));
    }
    pdf_doc.objects.insert(
        page_tree,
        dictionary! {"Type"=>"Pages","Count"=>i64::try_from(kids.len())?,"Kids"=>kids}.into(),
    );
    let root = pdf_doc.add_object(dictionary! {"Type"=>"Catalog","Pages"=>page_tree});
    pdf_doc.trailer.set("Root", root);
    pdf_doc.prune_objects();
    let folded = dir.path().join("folded.pdf");
    pdf_doc.save(&folded)?;
    drop(pdf_doc);
    copy.file_path = folded.to_string_lossy().into_owned();
    copy.page_count = i32::try_from(plans.len())?;
    stage.upsert_document(&copy)?;
    for key in [
        "reader.extended-note-mode",
        "reader.extended-note-margin-width",
    ] {
        if let Some(value) = PreferenceCatalog::get(db, key)? {
            PreferenceCatalog::set(&stage, key, &value)?;
        }
    }
    let count = retain_notes(db, &stage, &copy.id, sid.unwrap_or(""), &plans, notes)?;
    let mut opts = layer_options(PdfExportMode::Flattened);
    opts.include_excerpts = false;
    opts.include_annotations = false;
    let final_pdf = dir.path().join("with-paper.pdf");
    let report = pdf::export_document_pdf(&stage, Some(&copy.id), sid, &final_pdf, &opts)?;
    let mut staged = NamedTempFile::new_in(dest.parent().context("Missing output parent")?)?;
    let (width, height) = if ext == "png" {
        let (w, h) = write_png(staged.as_file_mut(), &final_pdf, args.scale)?;
        (Some(w), Some(h))
    } else {
        std::io::copy(&mut fs::File::open(&final_pdf)?, staged.as_file_mut())?;
        (None, None)
    };
    staged.as_file().sync_all()?;
    let size = staged.as_file().metadata()?.len();
    ensure!(size > 0, "Empty folded output");
    staged.persist(&dest)?;
    let summary = json!({"documentID":doc.id,"studySetID":sid,"foldID":args.fold,"outputPath":dest,"pageCount":report.exported_page_count,
        "pixelWidth":width,"pixelHeight":height,"byteSize":size,"includedNoteCount":count});
    if out.quiet {
        out.emit(&dest.to_string_lossy().as_ref(), String::new)
    } else {
        out.emit(&summary, || {
            format!(
                "{} pages exported to {}",
                report.exported_page_count,
                dest.display()
            )
        })
    }
}

pub(super) fn notes(
    db: &AexusDatabase,
    out: &Output,
    document: String,
    studyset: Option<String>,
    path: PathBuf,
    scale: f64,
) -> Result<()> {
    run(
        db,
        out,
        Args {
            document,
            fold: None,
            out: path,
            studyset,
            scale,
        },
    )
}
