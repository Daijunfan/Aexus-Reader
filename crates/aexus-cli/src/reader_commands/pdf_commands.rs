use super::*;
use aexus_core::{
    epub_engine::parse_epub, import::read_office_or_text, pdf_engine as pdf, theme_palette,
};
use anyhow::{bail, ensure, Context};
use image::{
    AnimationDecoder, DynamicImage, ImageDecoder, ImageEncoder, ImageFormat, ImageReader, RgbaImage,
};
use resvg::{tiny_skia, usvg};
use serde_json::Value;
use std::{
    collections::BTreeSet,
    fs,
    io::BufReader,
    path::{Path, PathBuf},
};
use tempfile::NamedTempFile;

#[derive(clap::Args)]
pub(super) struct Target {
    #[arg(value_name = "DOCUMENT")]
    id: Option<String>,
    #[arg(long="doc", aliases=["document","id"], short='d')]
    document: Option<String>,
}
impl Target {
    fn selector(&self) -> Result<&str> {
        ensure!(
            self.id.is_none() || self.document.is_none(),
            "Choose a single document selector"
        );
        self.document
            .as_deref()
            .or(self.id.as_deref())
            .context("A document ID is required")
    }
}
#[derive(clap::Args)]
pub(super) struct Selection {
    #[command(flatten)]
    target: Target,
    #[arg(value_name = "PAGE-RANGE")]
    range: Option<String>,
    #[arg(long, alias = "page", short = 'p', conflicts_with = "all")]
    pages: Option<String>,
    #[arg(long)]
    all: bool,
    #[arg(long = "lang", alias = "languages", value_delimiter = ',')]
    languages: Vec<String>,
}

#[derive(clap::Args)]
pub(super) struct Region {
    #[arg(long="rect",aliases=["bounds","crop"],allow_hyphen_values=true)]
    rect: Option<String>,
    #[arg(long,num_args=0..=1,default_missing_value="true",require_equals=true)]
    normalized: Option<bool>,
    #[arg(long, conflicts_with = "normalized")]
    no_normalized: bool,
}
impl Region {
    fn rect(&self) -> Result<Option<CodableRect>> {
        self.rect
            .as_deref()
            .map(|s| {
                let n = s
                    .split(',')
                    .map(|p| p.trim().parse::<f64>())
                    .collect::<std::result::Result<Vec<_>, _>>()?;
                ensure!(
                    n.len() == 4 && n.iter().all(|n| n.is_finite()) && n[2] > 0.0 && n[3] > 0.0,
                    "Expected a finite x,y,width,height rectangle with positive dimensions"
                );
                Ok(CodableRect {
                    x: n[0],
                    y: n[1],
                    width: n[2],
                    height: n[3],
                    is_normalized: !self.no_normalized
                        && self
                            .normalized
                            .unwrap_or_else(|| n.iter().all(|n| (0.0..=1.0).contains(n))),
                })
            })
            .transpose()
    }
}
#[derive(Subcommand)]
pub(super) enum Doc {
    Cover {
        #[command(flatten)]
        target: Target,
        #[arg(value_name = "OUTPUT")]
        destination: Option<PathBuf>,
        #[arg(long,aliases=["from","replace","input","image"],conflicts_with="regenerate")]
        set: Option<PathBuf>,
        #[arg(long, alias = "refresh")]
        regenerate: bool,
        #[arg(long, alias = "output", conflicts_with = "destination")]
        out: Option<PathBuf>,
        #[arg(long, short = 'p', default_value_t = 0)]
        page: i32,
        #[arg(long, alias = "size", default_value_t = 640.0)]
        max_dim: f64,
    },
    #[command(aliases=["text","pages"])]
    PageText {
        #[command(flatten)]
        selection: Selection,
        #[arg(long, alias = "ocr")]
        run_ocr: bool,
    },
    #[command(aliases=["render","rasterize"])]
    RenderPage {
        #[command(flatten)]
        target: Target,
        #[arg(long, short = 'p', default_value_t = 0)]
        page: i32,
        #[arg(long, default_value_t = 2.0)]
        scale: f64,
        #[arg(long, alias = "preset", default_value = "lightWhite")]
        theme: String,
        #[arg(long, alias = "annotations")]
        with_annotations: bool,
        #[arg(long,aliases=["study-set","studyset-id"],short='s')]
        studyset: Option<String>,
        #[command(flatten)]
        region: Region,
        #[arg(long, alias = "output", short = 'o')]
        out: Option<PathBuf>,
    },
    Ocr {
        #[command(flatten)]
        selection: Selection,
    },
}
impl Doc {
    pub(super) fn mutates_history(&self) -> bool {
        !matches!(self, Self::RenderPage { .. })
    }
}

#[derive(clap::Args)]
pub(super) struct Capture {
    #[arg(long = "doc", alias = "document", short = 'd')]
    document: Option<String>,
    #[arg(long, short = 'p', default_value_t = 0)]
    page: i32,
    #[arg(long,aliases=["study-set","studyset-id"],short='s')]
    studyset: Option<String>,
    #[command(flatten)]
    region: Region,
    #[arg(long,short='c',default_value_t=0,value_parser=clap::value_parser!(i32).range(0..=15))]
    color: i32,
    #[arg(long = "lang", alias = "languages", value_delimiter = ',')]
    languages: Vec<String>,
    #[arg(long, visible_aliases = ["auto-node", "add-to-map"], conflicts_with = "no_node")]
    add_node: bool,
    #[arg(long, alias = "no-add-to-map")]
    no_node: bool,
    #[arg(long, alias = "parent-id")]
    parent: Option<String>,
    #[arg(long = "tag", alias = "tags", value_delimiter = ',')]
    tags: Vec<String>,
}
#[derive(clap::Args)]
pub(super) struct OcrArgs {
    #[arg(value_name = "EXCERPT-OR-DOCUMENT")]
    id: Option<String>,
    #[arg(long, alias = "id")]
    excerpt: Option<String>,
    #[command(flatten)]
    capture: Capture,
    #[arg(long)]
    replace_text: bool,
    #[arg(long)]
    create_excerpt: bool,
}
#[derive(Subcommand)]
pub(super) enum ExcerptCmd {
    #[command(aliases=["rect","crop"])]
    CreateRect {
        #[arg(value_name = "DOCUMENT")]
        id: Option<String>,
        #[command(flatten)]
        capture: Capture,
        #[arg(long,aliases=["content","quote"])]
        text: Option<String>,
        #[arg(long, alias = "run-ocr")]
        ocr: bool,
    },
    Ocr(OcrArgs),
    OcrRect(OcrArgs),
}
impl ExcerptCmd {
    pub(super) fn mutates_history(&self) -> bool {
        match self {
            Self::CreateRect { .. } => true,
            Self::Ocr(a) | Self::OcrRect(a) => {
                a.create_excerpt
                    || a.capture.studyset.is_some()
                    || a.excerpt.is_some()
                    || (a.id.is_some() && a.capture.document.is_none())
            }
        }
    }
}

fn input_path(db: &AexusDatabase, stored: &str) -> PathBuf {
    let p = Path::new(stored);
    if p.is_absolute() {
        p.to_owned()
    } else {
        db.storage_root().join(p)
    }
}
fn scoped(db: &AexusDatabase, d: &AexusDocument, sid: Option<&str>) -> Result<Option<StudySet>> {
    let s = sid.map(|id| study_set(db, id, false)).transpose()?;
    if let Some(s) = &s {
        ensure!(
            s.document_ids.contains(&d.id),
            "Document is outside the selected study set"
        );
    }
    Ok(s)
}

fn pages(spec: &str, total: i32) -> Result<Vec<i32>> {
    ensure!(total > 0, "Document has no readable pages");
    if spec.trim().eq_ignore_ascii_case("all") {
        return Ok((0..total).collect());
    }
    let mut set = BTreeSet::new();
    for part in spec.split(',') {
        let parse = |s: &str| -> Result<i32> {
            let s = s.trim();
            ensure!(
                !s.is_empty() && s.bytes().all(|b| b.is_ascii_digit()),
                "Invalid page range {part}"
            );
            Ok(s.parse()?)
        };
        let (a, b) = part.split_once('-').unwrap_or((part, part));
        let lo = parse(a)?;
        let hi = parse(b)?;
        ensure!(
            lo <= hi && hi < total,
            "Page range {part} outside 0..{total}"
        );
        set.extend(lo..=hi);
    }
    Ok(set.into_iter().collect())
}

fn selection(s: &Selection) -> Result<(&str, &str)> {
    let (id, pos) = if let Some(id) = s.target.document.as_deref() {
        ensure!(s.range.is_none(), "Too many page selectors");
        (id, s.target.id.as_deref())
    } else {
        (
            s.target
                .id
                .as_deref()
                .context("A document ID is required")?,
            s.range.as_deref(),
        )
    };
    ensure!(
        (pos.is_some() as usize + s.pages.is_some() as usize + s.all as usize) <= 1,
        "Choose one page selector"
    );
    Ok((
        id,
        if s.all {
            "all"
        } else {
            s.pages.as_deref().or(pos).unwrap_or("0")
        },
    ))
}

fn svg_xml(s: &str) -> String {
    s.chars()
        .filter(|c| *c >= '\u{20}' || matches!(c, '\t' | '\r' | '\n'))
        .collect::<String>()
        .replace('&', "&amp;")
        .replace('<', "&lt;")
        .replace('>', "&gt;")
        .replace('"', "&quot;")
}
fn hex(s: &str) -> Result<[u8; 3]> {
    let s = s.strip_prefix('#').unwrap_or(s);
    ensure!(s.len() == 6 && s.is_ascii(), "Invalid paper color");
    Ok([
        u8::from_str_radix(&s[..2], 16)?,
        u8::from_str_radix(&s[2..4], 16)?,
        u8::from_str_radix(&s[4..], 16)?,
    ])
}

fn paint_svg(
    body: &str,
    width: u32,
    height: u32,
    world_w: f64,
    world_h: f64,
    fonts: bool,
) -> Result<RgbaImage> {
    ensure!(
        width > 0 && height > 0 && u64::from(width) * u64::from(height) <= 36_000_000,
        "Raster surface is too large"
    );
    let source=format!("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"{width}\" height=\"{height}\" viewBox=\"0 0 {world_w} {world_h}\" preserveAspectRatio=\"none\">{body}</svg>");
    let mut opts = usvg::Options::default();
    opts.image_href_resolver.resolve_string = Box::new(|_, _| None);
    if fonts {
        opts.fontdb_mut().load_system_fonts();
        opts.languages = vec!["zh-CN".into(), "en".into()];
    }
    let tree = usvg::Tree::from_str(&source, &opts)?;
    let mut pix = tiny_skia::Pixmap::new(width, height).context("Cannot allocate page canvas")?;
    resvg::render(&tree, tiny_skia::Transform::identity(), &mut pix.as_mut());
    let mut bytes = pix.take();
    for pixel in bytes.chunks_exact_mut(4) {
        let a = u32::from(pixel[3]);
        if a != 0 && a != 255 {
            for c in &mut pixel[..3] {
                *c = ((u32::from(*c) * 255 + a / 2) / a).min(255) as u8;
            }
        }
    }
    RgbaImage::from_raw(width, height, bytes).context("Invalid page canvas")
}

pub(super) struct ReaderPage<'a> {
    db: &'a AexusDatabase,
    doc: AexusDocument,
    path: PathBuf,
    _tmp: Option<tempfile::TempDir>,
    total: i32,
    chapters: Option<Vec<String>>,
    markdown: Option<String>,
}

fn animation<'a>(
    reader: BufReader<fs::File>,
    fmt: ImageFormat,
) -> Result<Option<image::Frames<'a>>> {
    match fmt {
        ImageFormat::Gif => Ok(Some(
            image::codecs::gif::GifDecoder::new(reader)?.into_frames(),
        )),
        ImageFormat::Png => {
            let d = image::codecs::png::PngDecoder::new(reader)?;
            if d.is_apng()? {
                Ok(Some(d.apng()?.into_frames()))
            } else {
                Ok(None)
            }
        }
        ImageFormat::WebP => {
            let d = image::codecs::webp::WebPDecoder::new(reader)?;
            if d.has_animation() {
                Ok(Some(d.into_frames()))
            } else {
                Ok(None)
            }
        }
        _ => Ok(None),
    }
}
fn image_frames(file: &Path) -> Result<Option<image::Frames<'static>>> {
    let r = ImageReader::open(file)?.with_guessed_format()?;
    let kind = r.format().context("Unknown image format")?;
    animation(BufReader::new(fs::File::open(file)?), kind)
}
fn image_page(path: &Path, page: i32) -> Result<DynamicImage> {
    if let Some(mut frames) = image_frames(path)? {
        return Ok(DynamicImage::ImageRgba8(
            frames
                .nth(usize::try_from(page)?)
                .context("Image frame out of range")??
                .into_buffer(),
        ));
    }
    ensure!(page == 0, "Image frame out of range");
    let mut d = ImageReader::open(path)?
        .with_guessed_format()?
        .into_decoder()?;
    let orient = d.orientation()?;
    let mut image = DynamicImage::from_decoder(d)?;
    image.apply_orientation(orient);
    Ok(image)
}
impl<'a> ReaderPage<'a> {
    pub(super) fn new(db: &'a AexusDatabase, d: AexusDocument) -> Result<Self> {
        let mut path = input_path(db, &d.file_path);
        let mut tmp = None;
        let (mut chapters, mut markdown) = (None, None);
        let total = match d.format {
            DocumentFormat::Pdf => {
                if d.virtual_pdf.is_some() {
                    let work = tempfile::tempdir()?;
                    path = work.path().join("source.pdf");
                    let opts = pdf::PdfExportOptions {
                        mode: pdf::PdfExportMode::Source,
                        ..Default::default()
                    };
                    pdf::export_document_pdf(db, Some(&d.id), None, &path, &opts)?;
                    tmp = Some(work);
                }
                let n = lopdf::Document::load(&path)?.get_pages().len();
                i32::try_from(n)?
            }
            DocumentFormat::Image => {
                if let Some(frames) = image_frames(&path)? {
                    let mut n = 0i32;
                    for f in frames {
                        f?;
                        n = n.checked_add(1).context("Too many image frames")?;
                    }
                    n
                } else {
                    1
                }
            }
            DocumentFormat::Epub => {
                let text: Vec<_> = parse_epub(&path)?
                    .chapters
                    .into_iter()
                    .map(|c| c.plain_text)
                    .collect();
                let n = i32::try_from(text.len())?;
                chapters = Some(text);
                n
            }
            DocumentFormat::Markdown => {
                let ext = path
                    .extension()
                    .and_then(|s| s.to_str())
                    .unwrap_or("md")
                    .to_ascii_lowercase();
                markdown = Some(read_office_or_text(&path, &ext)?);
                1
            }
            DocumentFormat::Media => bail!("Use the media timeline for audio/video"),
        };
        ensure!(total > 0, "Document has no readable pages");
        Ok(Self {
            db,
            doc: d,
            path,
            _tmp: tmp,
            total,
            chapters,
            markdown,
        })
    }

    pub(super) fn raw(&self, page: i32, cached: &str) -> Result<String> {
        if let Some(text) = &self.markdown {
            return Ok(text.clone());
        }
        if !cached.is_empty() {
            return Ok(cached.into());
        }
        if let Some(ch) = &self.chapters {
            return Ok(ch[page as usize].clone());
        }
        if self.doc.format == DocumentFormat::Pdf {
            return Ok(pdf::extract_pdf_page_spans(&self.path, page)?
                .into_iter()
                .map(|s| s.text)
                .collect::<Vec<_>>()
                .join("\n"));
        }
        Ok(String::new())
    }
    pub(super) fn image(&self, page: i32, scale: f64, theme: ThemePreset) -> Result<(RgbaImage, f64, f64)> {
        ensure!(
            (0..self.total).contains(&page),
            "Page {page} outside 0..{}",
            self.total
        );
        let pal = theme_palette(theme);
        let paper = hex(pal.reader_paper_background)?;
        let preserve = PreferenceCatalog::get(self.db, "reader.preserve-image-colors")?.as_deref()
            != Some("false");
        if self.doc.format == DocumentFormat::Pdf {
            let tile = pdf::render_pdf_page_png_with_options(
                &self.path,
                page,
                scale as f32,
                pal.is_dark,
                Some(paper),
                preserve,
            )?;
            let img = image::load_from_memory_with_format(
                &aexus_mind::decode_resource(&tile.png_base64)?,
                ImageFormat::Png,
            )?
            .to_rgba8();
            return Ok((img, tile.page_width_pt, tile.page_height_pt));
        }
        let (mut img, w, h) = if self.doc.format == DocumentFormat::Image {
            let image = image_page(&self.path, page)?.to_rgba8();
            let (w, h) = image.dimensions();
            (image, f64::from(w), f64::from(h))
        } else {
            let (w, h) = (595.28_f64, 841.89_f64);
            let (raw, _) = self.db.get_document_page_text(&self.doc.id, page)?;
            let text = self.raw(page, &raw)?;
            let mut body=format!("<rect width=\"100%\" height=\"100%\" fill=\"white\"/><g font-family=\"PingFang SC,Microsoft YaHei,Arial,sans-serif\" fill=\"#202125\"><text x=\"38\" y=\"53\" font-size=\"20\" font-weight=\"bold\">{}</text>",svg_xml(&self.doc.title));
            let mut y = 87;
            let mut line = String::new();
            let mut advance = 0.0;
            for c in text.chars().chain(std::iter::once('\n')) {
                if c == '\r' {
                    continue;
                }
                let width = if c.is_ascii() { 7.2 } else { 13.0 };
                if c == '\n' || advance + width > w - 78.0 {
                    body.push_str(&format!("<text x=\"38\" y=\"{y}\" font-size=\"13\" xml:space=\"preserve\">{}</text>",svg_xml(&line)));
                    line.clear();
                    advance = 0.0;
                    y += 20;
                    if y > 790 {
                        break;
                    }
                }
                if c != '\n' {
                    line.push(c);
                    advance += width;
                }
            }
            body.push_str(&format!("<text x=\"297\" y=\"818\" font-size=\"11\" text-anchor=\"middle\">{} / {}</text></g>",page+1,self.total));
            (
                paint_svg(
                    &body,
                    (w * scale).round() as u32,
                    (h * scale).round() as u32,
                    w,
                    h,
                    true,
                )?,
                w,
                h,
            )
        };
        if theme != ThemePreset::LightWhite {
            pdf::apply_paper_theme(&mut img, paper, pal.is_dark, preserve);
        }
        Ok((img, w, h))
    }
}

fn output(out: &Output, data: Value, quiet: Vec<String>, human: String) -> Result<()> {
    if out.quiet {
        out.emit(&quiet, String::new)
    } else {
        out.emit(&data, || human)
    }
}
fn abs_path(path: &Path) -> Result<PathBuf> {
    if path.exists() {
        return Ok(fs::canonicalize(path)?);
    }
    let parent = path
        .parent()
        .filter(|p| !p.as_os_str().is_empty())
        .unwrap_or(Path::new("."));
    fs::create_dir_all(parent)?;
    Ok(fs::canonicalize(parent)?.join(path.file_name().context("Missing output filename")?))
}
fn guard_output(db: &AexusDatabase, path: &Path) -> Result<PathBuf> {
    let dst = abs_path(path)?;
    if dst.exists() {
        let db_path = fs::canonicalize(&db.db_path).ok();
        ensure!(
            Some(&dst) != db_path.as_ref(),
            "Output would overwrite the database"
        );
        if let Some(p) = &db_path {
            for ext in ["-wal", "-shm", "-journal"] {
                let mut side = p.as_os_str().to_owned();
                side.push(ext);
                ensure!(
                    dst != PathBuf::from(side),
                    "Output would overwrite a database journal"
                );
            }
        }
        for d in db.list_documents(true)? {
            for f in std::iter::once(&d.file_path).chain(d.original_file_path.iter()) {
                ensure!(
                    fs::canonicalize(input_path(db, f)).ok().as_ref() != Some(&dst),
                    "Output would overwrite a document source"
                );
            }
        }
    }
    Ok(dst)
}
fn save_png(image: &RgbaImage, path: &Path) -> Result<u64> {
    let tmp = NamedTempFile::new_in(path.parent().context("Missing output directory")?)?;
    image::codecs::png::PngEncoder::new(tmp.as_file()).write_image(
        image.as_raw(),
        image.width(),
        image.height(),
        image::ExtendedColorType::Rgba8,
    )?;
    tmp.as_file().sync_all()?;
    let n = tmp.as_file().metadata()?.len();
    tmp.persist(path)?;
    Ok(n)
}

fn area(x: f64, y: f64, width: f64, height: f64) -> CodableRect {
    CodableRect {
        x,
        y,
        width,
        height,
        is_normalized: true,
    }
}
fn viewport(
    reader: &ReaderPage,
    page: i32,
    rect: CodableRect,
    w: f64,
    h: f64,
) -> Result<CodableRect> {
    let mut r = if reader.doc.format == DocumentFormat::Pdf {
        pdf::normalize_native_pdf_rect(&reader.path, page, rect)?
    } else if rect.is_normalized {
        area(rect.x, 1.0 - rect.y - rect.height, rect.width, rect.height)
    } else {
        area(
            rect.x / w,
            1.0 - (rect.y + rect.height) / h,
            rect.width / w,
            rect.height / h,
        )
    };
    let right = (r.x + r.width).clamp(0., 1.);
    let bottom = (r.y + r.height).clamp(0., 1.);
    r.x = r.x.clamp(0., 1.);
    r.y = r.y.clamp(0., 1.);
    r.width = right - r.x;
    r.height = bottom - r.y;
    ensure!(
        r.width > 0. && r.height > 0.,
        "Crop does not intersect the page"
    );
    Ok(r)
}

// Core migration and the reader canvas store normalized top-left geometry. Absolute PDF
// records still use PDFKit points and require the page's crop/rotation transform.
fn stored_rect(
    reader: &ReaderPage,
    page: i32,
    r: CodableRect,
    w: f64,
    h: f64,
) -> Result<CodableRect> {
    if r.is_normalized {
        Ok(r)
    } else {
        viewport(reader, page, r, w, h)
    }
}
fn overlay(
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

#[derive(Clone, Copy)]
enum Crop {
    Native(CodableRect),
    Stored(CodableRect),
}
struct Rendered {
    image: RgbaImage,
    rect: Option<CodableRect>,
    excerpts: usize,
    annotations: usize,
}
fn render(
    reader: &ReaderPage,
    page: i32,
    scale: f64,
    theme: ThemePreset,
    crop: Option<Crop>,
    annotations: bool,
    scope: Option<&StudySet>,
) -> Result<Rendered> {
    ensure!(
        scale.is_finite() && scale > 0.,
        "Scale must be finite and positive"
    );
    let (mut img, w, h) = reader.image(page, scale.clamp(0.5, 4.), theme)?;
    let counts = if annotations {
        overlay(reader, page, scope, theme, &mut img, w, h)?
    } else {
        (0, 0)
    };
    let rect = crop
        .map(|c| match c {
            Crop::Native(r) => viewport(reader, page, r, w, h),
            Crop::Stored(r) => stored_rect(reader, page, r, w, h),
        })
        .transpose()?;
    if let Some(r) = rect {
        let (pw, ph) = img.dimensions();
        let (pwf, phf) = (f64::from(pw), f64::from(ph));
        let x = (r.x * pwf).floor().clamp(0., pwf) as u32;
        let y = (r.y * phf).floor().clamp(0., phf) as u32;
        let right = ((r.x + r.width) * pwf).ceil().clamp(0., pwf) as u32;
        let bottom = ((r.y + r.height) * phf).ceil().clamp(0., phf) as u32;
        ensure!(right > x && bottom > y, "Crop does not intersect the image");
        img = image::imageops::crop_imm(&img, x, y, right - x, bottom - y).to_image();
    }
    Ok(Rendered {
        image: img,
        rect,
        excerpts: counts.0,
        annotations: counts.1,
    })
}

fn recognize(path: &Path, languages: &[String]) -> Result<aexus_core::ocr::OcrResult> {
    if languages.is_empty() {
        run_offline_ocr(path)
    } else {
        ensure!(
            languages.iter().all(|s| !s.trim().is_empty()),
            "Empty OCR language code"
        );
        aexus_core::ocr::run_offline_ocr_with_languages(path, languages)
    }
}
pub(super) fn ocr_page(reader: &ReaderPage, page: i32, langs: &[String]) -> Result<String> {
    let tile = render(reader, page, 2., ThemePreset::LightWhite, None, false, None)?;
    let tmp = tempfile::tempdir()?;
    let path = tmp.path().join("page.png");
    save_png(&tile.image, &path)?;
    Ok(recognize(&path, langs)?.text)
}
fn text_pages(
    db: &AexusDatabase,
    out: &Output,
    selection_args: Selection,
    ocr_only: bool,
    live_ocr: bool,
) -> Result<()> {
    let (id, spec) = selection(&selection_args)?;
    let doc = match document(db, id, false) {
        Ok(d) => d,
        Err(_)
            if ocr_only
                && Path::new(id).is_file()
                && selection_args.target.document.is_none()
                && spec == "0" =>
        {
            let res = recognize(Path::new(id), &selection_args.languages)?;
            return output(out, json!(res), vec![res.text.clone()], res.text);
        }
        Err(e) => return Err(e),
    };
    let reader = ReaderPage::new(db, doc)?;
    let mut result = Vec::new();
    let mut human = Vec::new();
    let mut ids = Vec::new();
    for page in pages(spec, reader.total)? {
        let (old_raw, old_ocr) = db.get_document_page_text(&reader.doc.id, page)?;
        let raw = reader.raw(page, &old_raw)?;
        let ocr = if ocr_only || (live_ocr && old_ocr.is_empty()) {
            ocr_page(&reader, page, &selection_args.languages)?
        } else {
            old_ocr.clone()
        };
        if raw != old_raw || ocr != old_ocr {
            db.upsert_document_page(&reader.doc.id, page, &reader.doc.title, &raw, &ocr)?;
        }
        let combined = if !raw.is_empty() && !ocr.is_empty() && raw != ocr {
            format!("{raw}\n{ocr}")
        } else if !raw.is_empty() {
            raw.clone()
        } else {
            ocr.clone()
        };
        let text = if ocr_only { &ocr } else { &combined };
        human.push(format!("P. {}\n{text}", page + 1));
        ids.push(format!("{}#p{page}", reader.doc.id));
        if ocr_only {
            result.push(json!({"documentID":reader.doc.id,"pageIndex":page,"characterCount":ocr.chars().count(),"text":ocr}));
        } else {
            result.push(json!({"documentID":reader.doc.id,"documentTitle":reader.doc.title,"pageIndex":page,"pageNumber":page+1,
            "rawText":raw,"ocrText":ocr,"combinedText":combined,"characterCount":combined.chars().count(),"hasOCR":!ocr.is_empty()}));
        }
    }
    let payload = if result.len() == 1 && !ocr_only {
        let single = result.remove(0);
        ids = vec![single["combinedText"].as_str().unwrap_or("").to_owned()];
        single
    } else {
        json!(result)
    };
    output(out, payload, ids, human.join("\n\n"))
}

pub(super) fn doc(db: &AexusDatabase, out: &Output, action: Doc) -> Result<()> {
    match action {
        Doc::PageText { selection, run_ocr } => text_pages(db, out, selection, false, run_ocr),
        Doc::Ocr { selection } => text_pages(db, out, selection, true, true),
        Doc::RenderPage {
            target,
            page,
            scale,
            theme,
            with_annotations,
            studyset,
            region,
            out: dest,
        } => {
            let d = document(db, target.selector()?, false)?;
            let scope = scoped(db, &d, studyset.as_deref())?;
            let theme = ThemePreset::from_str_loose(&theme).context("Unknown reader theme")?;
            let reader = ReaderPage::new(db, d)?;
            let tile = render(
                &reader,
                page,
                scale,
                theme,
                region.rect()?.map(Crop::Native),
                with_annotations,
                scope.as_ref(),
            )?;
            let out_path = guard_output(
                db,
                &dest.unwrap_or_else(|| {
                    db.media_dir().join(format!(
                        "render_{}_p{page}_{}_{}x.png",
                        reader.doc.id.chars().take(8).collect::<String>(),
                        theme.as_str(),
                        scale.clamp(0.5, 4.)
                    ))
                }),
            )?;
            let count = save_png(&tile.image, &out_path)?;
            let data = json!({"documentID":reader.doc.id,"documentTitle":reader.doc.title,"pageIndex":page,"pageNumber":page+1,
                "scale":scale.clamp(0.5,4.),"theme":theme,"withAnnotations":with_annotations,"excerptOverlayCount":tile.excerpts,
                "annotationOverlayCount":tile.annotations,"widthPixels":tile.image.width(),"heightPixels":tile.image.height(),"sizeBytes":count,"outputPath":out_path});
            output(
                out,
                data,
                vec![out_path.display().to_string()],
                format!(
                    "{} × {} PNG · {}",
                    tile.image.width(),
                    tile.image.height(),
                    out_path.display()
                ),
            )
        }
        Doc::Cover {
            target,
            destination,
            set,
            regenerate,
            out: dest,
            page,
            max_dim,
        } => {
            ensure!(
                max_dim.is_finite() && max_dim > 0.,
                "Maximum cover dimension must be positive"
            );
            let d = document(db, target.selector()?, false)?;
            let old = d
                .cover_image_path
                .as_deref()
                .map(|p| input_path(db, p))
                .filter(|p| p.is_file());
            let dst = dest
                .or(destination)
                .as_deref()
                .map(|p| guard_output(db, p))
                .transpose()?;
            let mut action = "inspected";
            let existing = if set.is_some() || regenerate || old.is_none() {
                let image = if let Some(src) = set {
                    action = "replaced";
                    image_page(&src, 0)?.to_rgba8()
                } else {
                    action = if regenerate {
                        "regenerated"
                    } else {
                        "generated"
                    };
                    let reader = ReaderPage::new(db, d.clone())?;
                    render(
                        &reader,
                        page.clamp(0, reader.total - 1),
                        (max_dim / 595.28).clamp(1., 3.),
                        ThemePreset::LightWhite,
                        None,
                        false,
                        None,
                    )?
                    .image
                };
                fs::create_dir_all(db.media_dir())?;
                // Publish a new immutable media object so undo and concurrent readers retain their old cover.
                let file = db.media_dir().join(format!(
                    "cover_{}_{}.png",
                    uuid::Uuid::new_v4(),
                    &d.id
                        .chars()
                        .filter(char::is_ascii_alphanumeric)
                        .take(8)
                        .collect::<String>()
                ));
                save_png(&image, &file)?;
                let fresh = db.get_document(&d.id)?.context("Document was removed")?;
                if fresh.cover_image_path != d.cover_image_path || fresh.is_trashed {
                    let _ = fs::remove_file(&file);
                    bail!("Cover changed while rendering; retry");
                }
                if let Err(e) = patch_document(db, &fresh, json!({"coverImagePath":file})) {
                    let _ = fs::remove_file(&file);
                    return Err(e);
                }
                file
            } else {
                old.context("Missing cover")?
            };
            let active = fs::canonicalize(&existing)?;
            let path = if let Some(dst) = dst {
                if dst != active {
                    let mut tmp =
                        NamedTempFile::new_in(dst.parent().context("Missing destination parent")?)?;
                    std::io::copy(&mut fs::File::open(&active)?, tmp.as_file_mut())?;
                    tmp.as_file().sync_all()?;
                    tmp.persist(&dst)?;
                }
                if action == "inspected" {
                    action = "exported";
                }
                dst
            } else {
                active.clone()
            };
            let (w, h) = image::image_dimensions(&path)?;
            let bytes = fs::metadata(&path)?.len();
            let data = json!({"documentID":d.id,"documentTitle":d.title,"action":action,"coverImagePath":active,"outputPath":path,"widthPixels":w,"heightPixels":h,"sizeBytes":bytes});
            output(
                out,
                data,
                vec![path.display().to_string()],
                format!("Cover {action}: {w} × {h} · {}", path.display()),
            )
        }
    }
}

fn managed_crop(db: &AexusDatabase, image: &RgbaImage) -> Result<tempfile::TempPath> {
    fs::create_dir_all(db.media_dir())?;
    let temp = tempfile::Builder::new()
        .prefix("excerpt_")
        .suffix(".png")
        .tempfile_in(db.media_dir())?;
    image::codecs::png::PngEncoder::new(temp.as_file()).write_image(
        image.as_raw(),
        image.width(),
        image.height(),
        image::ExtendedColorType::Rgba8,
    )?;
    Ok(temp.into_temp_path())
}

fn selection_text(reader: &ReaderPage, page: i32, r: Option<CodableRect>) -> Result<String> {
    if reader.doc.format != DocumentFormat::Pdf {
        return Ok(String::new());
    }
    let spans = pdf::extract_pdf_page_spans(&reader.path, page)?;
    Ok(spans
        .into_iter()
        .filter(|s| {
            r.map_or(true, |r| {
                s.x < r.x + r.width
                    && s.x + s.width > r.x
                    && s.y < r.y + r.height
                    && s.y + s.height > r.y
            })
        })
        .map(|s| s.text)
        .collect::<Vec<_>>()
        .join("\n")
        .trim()
        .into())
}
fn capture(
    db: &AexusDatabase,
    reader: &ReaderPage,
    scope: Option<&StudySet>,
    args: &Capture,
    page: i32,
    rect: Option<CodableRect>,
    path: &Path,
    text: String,
    ocr: Option<String>,
) -> Result<Excerpt> {
    if reader.doc.page_count != reader.total {
        patch_document(db, &reader.doc, json!({"pageCount":reader.total}))?;
    }
    let mut e = Excerpt::new(
        scope.map_or("", |s| s.id.as_str()),
        &reader.doc.id,
        page,
        text,
        args.color,
    );
    e.kind = if ocr.is_some() {
        ExcerptKind::OcrText
    } else {
        ExcerptKind::RectImage
    };
    e.image_path = Some(path.to_string_lossy().into_owned());
    e.ocr_text = ocr;
    e.rects = rect.into_iter().collect();
    e.tags = args
        .tags
        .iter()
        .map(|s| s.trim().trim_start_matches('#'))
        .filter(|s| !s.is_empty())
        .map(str::to_owned)
        .collect();
    let add = if args.no_node {
        Some(false)
    } else if args.add_node || args.parent.is_some() {
        Some(true)
    } else {
        None
    };
    ensure!(
        scope.is_some() || add != Some(true),
        "A study set is required to create a mind map topic"
    );
    let parent = if let (Some(s), Some(raw)) = (scope, args.parent.as_deref()) {
        let (_, book) = db.load_or_create_workbook(&s.id)?;
        let (sheet, id) = resolve_topic(&book, raw)?;
        Some((sheet, id))
    } else {
        None
    };
    db.capture_excerpt(
        e,
        add,
        parent.as_ref().map_or(0, |p| p.0),
        parent.as_ref().map(|p| p.1.as_str()),
    )
}
fn find_excerpt(db: &AexusDatabase, id: &str, scope: Option<&str>) -> Result<Option<Excerpt>> {
    let list = db.list_excerpts(scope, None)?;
    if let Some(e) = list.iter().find(|e| e.id == id) {
        return Ok(Some(e.clone()));
    }
    let prefix = nonempty(id, "excerpt identifier")?.to_ascii_lowercase();
    let mut matches = list
        .into_iter()
        .filter(|e| e.id.to_ascii_lowercase().starts_with(&prefix));
    let first = matches.next();
    ensure!(matches.next().is_none(), "Ambiguous excerpt prefix {id}");
    Ok(first)
}

pub(super) fn excerpt(db: &AexusDatabase, out: &Output, action: ExcerptCmd) -> Result<()> {
    match action {
        ExcerptCmd::CreateRect {
            id,
            capture: args,
            text,
            ocr,
        } => {
            let id = Target {
                id,
                document: args.document.clone(),
            };
            let d = document(db, id.selector()?, false)?;
            let study = scoped(db, &d, args.studyset.as_deref())?;
            let reader = ReaderPage::new(db, d)?;
            let page = args.page.clamp(0, reader.total - 1);
            let region = args
                .region
                .rect()?
                .context("create-rect requires --rect x,y,width,height")?;
            let tile = render(
                &reader,
                page,
                2.2,
                ThemePreset::LightWhite,
                Some(Crop::Native(region)),
                false,
                None,
            )?;
            let path = managed_crop(db, &tile.image)?;
            let recognized = if ocr || study.as_ref().is_some_and(|s| s.auto_ocr) {
                Some(recognize(&path, &args.languages)?.text)
            } else {
                None
            };
            let body = match text.filter(|s| !s.is_empty()) {
                Some(text) => text,
                None => match &recognized {
                    Some(s) => s.clone(),
                    None => selection_text(&reader, page, tile.rect)?,
                },
            };
            let e = capture(
                db,
                &reader,
                study.as_ref(),
                &args,
                page,
                tile.rect,
                &path,
                body,
                recognized,
            )?;
            let img = path.keep()?;
            output(
                out,
                json!({"excerpt":e,"excerptID":e.id,"nodeID":e.linked_node_id,"documentID":e.document_id,"studySetID":e.study_set_id,
                "pageIndex":page,"imagePath":img}),
                vec![e.id.clone()],
                format!("{} · P. {} · {}", e.id, page + 1, img.display()),
            )
        }
        ExcerptCmd::Ocr(a) => excerpt_ocr(db, out, a, false),
        ExcerptCmd::OcrRect(a) => excerpt_ocr(db, out, a, true),
    }
}

fn excerpt_ocr(db: &AexusDatabase, out: &Output, a: OcrArgs, require_rect: bool) -> Result<()> {
    let args = &a.capture;
    let scope = args
        .studyset
        .as_deref()
        .map(|s| study_set(db, s, false))
        .transpose()?;
    let raw = args.region.rect()?;
    ensure!(
        !require_rect || raw.is_some(),
        "ocr-rect requires --rect x,y,width,height"
    );
    ensure!(
        a.excerpt.is_none() || (args.document.is_none() && a.id.is_none()),
        "Choose one excerpt or document"
    );
    let selector = a
        .excerpt
        .as_deref()
        .or(a.id.as_deref().filter(|_| args.document.is_none()));
    let existing = if !require_rect {
        selector
            .map(|s| find_excerpt(db, s, scope.as_ref().map(|s| s.id.as_str())))
            .transpose()?
            .flatten()
    } else {
        None
    };
    if let Some(original) = existing {
        let d = db
            .get_document(&original.document_id)?
            .filter(|d| !d.is_trashed)
            .context("Source document is unavailable")?;
        let reader = ReaderPage::new(db, d)?;
        let region = raw
            .map(Crop::Native)
            .or_else(|| original.rects.first().copied().map(Crop::Stored));
        let tile = render(
            &reader,
            original.page_index,
            2.2,
            ThemePreset::LightWhite,
            region,
            false,
            None,
        )?;
        let path = managed_crop(db, &tile.image)?;
        let recognized = recognize(&path, &args.languages)?;
        let mut e = db
            .get_excerpt(&original.id)?
            .context("Excerpt was removed during OCR")?;
        ensure!(
            e.document_id == original.document_id
                && e.page_index == original.page_index
                && e.rects == original.rects
                && e.study_set_id == original.study_set_id,
            "Source region changed during OCR; retry"
        );
        if a.replace_text {
            ensure!(
                e.text == original.text,
                "Excerpt text changed during OCR; retry"
            );
        }
        let expected = e.clone();
        if a.replace_text || e.text.trim().is_empty() {
            e.text = recognized.text.clone();
        }
        let needs_path = e.image_path.is_none();
        if needs_path {
            e.image_path = Some(path.to_string_lossy().into_owned());
        }
        e.ocr_text = Some(recognized.text.clone());
        e.kind = ExcerptKind::OcrText;
        e.updated_at = now_millis();
        db.edit_excerpt_if_current(&expected, &e)?;
        if needs_path {
            path.keep()?;
        }
        let id = if recognized.text.is_empty() {
            e.id.clone()
        } else {
            recognized.text.clone()
        };
        return output(
            out,
            json!({"excerptID":e.id,"documentID":e.document_id,"pageIndex":e.page_index,"recognizedText":recognized.text,
            "imagePath":e.image_path,"nodeID":e.linked_node_id,"engine":recognized.engine}),
            vec![id],
            recognized.text,
        );
    }
    ensure!(a.excerpt.is_none(), "Excerpt was not found in this scope");
    let target = Target {
        id: a.id,
        document: args.document.clone(),
    };
    let d = document(db, target.selector()?, false)?;
    if let Some(s) = &scope {
        ensure!(
            s.document_ids.contains(&d.id),
            "Document is outside the selected study set"
        );
    }
    let reader = ReaderPage::new(db, d)?;
    let page = args.page.clamp(0, reader.total - 1);
    let tile = render(
        &reader,
        page,
        2.2,
        ThemePreset::LightWhite,
        raw.map(Crop::Native),
        false,
        None,
    )?;
    let path = managed_crop(db, &tile.image)?;
    let recognized = recognize(&path, &args.languages)?;
    let saved = if a.create_excerpt || scope.is_some() {
        Some(capture(
            db,
            &reader,
            scope.as_ref(),
            args,
            page,
            tile.rect,
            &path,
            recognized.text.clone(),
            Some(recognized.text.clone()),
        )?)
    } else {
        None
    };
    let path = path.keep()?;
    let quiet = saved
        .as_ref()
        .map(|c| c.id.clone())
        .unwrap_or_else(|| recognized.text.clone());
    output(
        out,
        json!({"documentID":reader.doc.id,"pageIndex":page,"rect":raw,"recognizedText":recognized.text,"engine":recognized.engine,
        "imagePath":path,"excerptID":saved.as_ref().map(|s|&s.id),"nodeID":saved.as_ref().and_then(|s|s.linked_node_id.as_ref())}),
        vec![quiet],
        format!("{}\n{}", recognized.text, path.display()),
    )
}
