//! Page sources own virtual PDF staging and decoded text for the full render lifetime.
use aexus_core::{
    epub_engine::parse_epub, import::read_office_or_text,
    models::{AexusDocument, DocumentFormat, ThemePreset}, pdf_engine as pdf,
    preferences::PreferenceCatalog, theme_palette, AexusDatabase,
};
use anyhow::{bail, ensure, Context, Result};
use image::{AnimationDecoder, DynamicImage, ImageDecoder, ImageFormat, ImageReader, RgbaImage};
use resvg::{tiny_skia, usvg};
use std::{fs, io::BufReader, path::{Path, PathBuf}};

const MAX_RASTER_PIXELS: u64 = 36_000_000;
pub(super) const TEXT_PAGE_WIDTH_PT: f64 = 595.28;
const TEXT_PAGE_HEIGHT_PT: f64 = 841.89;

pub(super) fn input_path(db: &AexusDatabase, stored: &str) -> PathBuf {
    let p = Path::new(stored);
    if p.is_absolute() {
        p.to_owned()
    } else {
        db.storage_root().join(p)
    }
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

pub(super) fn paint_svg(
    body: &str,
    width: u32,
    height: u32,
    world_w: f64,
    world_h: f64,
    fonts: bool,
) -> Result<RgbaImage> {
    ensure!(
        width > 0 && height > 0 && u64::from(width) * u64::from(height) <= MAX_RASTER_PIXELS,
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

pub(crate) struct ReaderPage<'a> {
    pub(super) db: &'a AexusDatabase,
    pub(super) doc: AexusDocument,
    pub(super) path: PathBuf,
    _tmp: Option<tempfile::TempDir>,
    pub(super) total: i32,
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
pub(super) fn image_page(path: &Path, page: i32) -> Result<DynamicImage> {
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
    pub(crate) fn new(db: &'a AexusDatabase, d: AexusDocument) -> Result<Self> {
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

    pub(crate) fn raw(&self, page: i32, cached: &str) -> Result<String> {
        ensure!(
            (0..self.total).contains(&page),
            "Page {page} outside 0..{}",
            self.total
        );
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
    pub(crate) fn image(&self, page: i32, scale: f64, theme: ThemePreset) -> Result<(RgbaImage, f64, f64)> {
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
            let (w, h) = (TEXT_PAGE_WIDTH_PT, TEXT_PAGE_HEIGHT_PT);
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
