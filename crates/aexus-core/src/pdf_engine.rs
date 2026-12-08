mod annotated_export;
mod line_bounds;
mod selection;
pub use selection::pdfium_selection_lines;
pub(crate) use annotated_export::{write_quickstart,write_reading_blocks,write_reading_pdf,ReadingBlock,ReadingRun};
pub(crate) fn distinct_output(output:&Path,protected:&[PathBuf])->Result<()> { annotated_export::ensure_distinct(output,protected) }
pub use annotated_export::{
    export_document_pdf, PdfExportMode, PdfExportOptions, PdfExportSummary,
};

use crate::models::{CodableRect, TocItem, VirtualPdfLayout};
use anyhow::{anyhow, Context, Result};
use base64::Engine as _;
use image::ImageEncoder;
use pdfium_render::prelude::*;
use serde::{Deserialize, Serialize};
use std::io::Cursor;
use std::path::{Path, PathBuf};
use std::sync::OnceLock;

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PdfPageInfo {
    pub page_index: i32,
    pub width: f64,
    pub height: f64,
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize)]
pub struct PdfSpanBounds {
    pub x:f64,
    pub y:f64,
    pub width:f64,
    pub height:f64,
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize)]
#[serde(rename_all="lowercase")]
pub enum PdfWritingDirection {Horizontal,Vertical}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PdfTextSpan {
    pub text: String,
    #[serde(default,skip_serializing_if="Option::is_none")]
    pub line_bounds:Option<PdfSpanBounds>,
    #[serde(default,skip_serializing_if="Option::is_none")]
    pub writing_direction:Option<PdfWritingDirection>,
    /// Normalized [0, 1] top-left coordinates relative to page
    pub x: f64,
    pub y: f64,
    pub width: f64,
    pub height: f64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PdfRenderedTile {
    pub page_index: i32,
    pub width_px: u32,
    pub height_px: u32,
    pub page_width_pt: f64,
    pub page_height_pt: f64,
    /// Affine from normalized, upper-left bitmap coordinates to native PDF points.
    #[serde(default, skip_serializing_if="Option::is_none")]
    pub display_to_page: Option<[f64;6]>,
    pub png_base64: String,
}

static PDFIUM_LIB_PATH: OnceLock<Option<PathBuf>> = OnceLock::new();

pub fn resolve_pdfium_library_path() -> Option<PathBuf> {
    PDFIUM_LIB_PATH
        .get_or_init(|| {
            let lib_name = if cfg!(target_os = "macos") {
                "libpdfium.dylib"
            } else if cfg!(target_os = "windows") {
                "pdfium.dll"
            } else {
                "libpdfium.so"
            };

            let mut candidates: Vec<PathBuf> = Vec::new();
            if let Ok(env_p) = std::env::var("AEXUS_PDFIUM_PATH") {
                let p = PathBuf::from(env_p);
                if p.is_file() {
                    candidates.push(p);
                } else {
                    candidates.push(p.join(lib_name));
                }
            }
            if let Ok(exe) = std::env::current_exe() {
                if let Some(dir) = exe.parent() {
                    candidates.push(dir.join(lib_name));
                    candidates.push(dir.join("resources").join("pdfium").join(lib_name));
                    candidates.push(dir.join("../Resources/resources/pdfium").join(lib_name));
                    candidates.push(dir.join("../Resources/pdfium").join(lib_name));
                }
            }
            if let Ok(cwd) = std::env::current_dir() {
                candidates.push(cwd.join("src-tauri/resources/pdfium").join(lib_name));
                candidates.push(cwd.join("resources/pdfium").join(lib_name));
                candidates.push(cwd.join(lib_name));
            }
            candidates.into_iter().find(|p| p.is_file())
        })
        .clone()
}

fn bind_pdfium() -> Result<Pdfium> {
    if let Some(path) = resolve_pdfium_library_path() {
        let bindings = Pdfium::bind_to_library(&path)
            .map_err(|e| anyhow!("bind pdfium at {}: {e}", path.display()))?;
        return Ok(Pdfium::new(bindings));
    }
    let bindings = Pdfium::bind_to_system_library()
        .map_err(|e| anyhow!("pdfium dynamic library not found: {e}"))?;
    Ok(Pdfium::new(bindings))
}

type PdfJob = Box<dyn FnOnce(Result<&Pdfium, &str>) + Send>;

fn with_pdfium<T: Send + 'static>(
    work: impl FnOnce(&Pdfium) -> Result<T> + Send + 'static,
) -> Result<T> {
    use std::sync::mpsc::{channel, Sender};
    // Pdfium owns process-wide native state. Its constructor/destructor must never race
    // other renders. Keeping the engine on its owner thread also works without unsafe Send.
    static WORKER: OnceLock<Result<Sender<PdfJob>, String>> = OnceLock::new();
    let queue = WORKER
        .get_or_init(|| {
            let (tx, rx) = channel::<PdfJob>();
            std::thread::Builder::new()
                .name("aexus-pdfium".into())
                .spawn(move || {
                    let engine = bind_pdfium().map_err(|e| e.to_string());
                    for job in rx {
                        job(engine.as_ref().map_err(String::as_str));
                    }
                })
                .map(|_| tx)
                .map_err(|e| e.to_string())
        })
        .as_ref()
        .map_err(|e| anyhow!("PDF worker: {e}"))?;
    let (done, result) = channel();
    queue
        .send(Box::new(move |engine| {
            let _ = done.send(engine.map_err(|e| anyhow!("{e}")).and_then(work));
        }))
        .map_err(|_| anyhow!("PDF worker disconnected"))?;
    result.recv().context("PDF worker stopped")?
}

pub fn pdfium_available() -> bool {
    with_pdfium(|_| Ok(())).is_ok()
}

fn checked_page_index(index: i32, count: u16) -> Result<u16> {
    let index = u16::try_from(index).context("invalid PDF page index")?;
    anyhow::ensure!(
        index < count,
        "PDF page index {index} outside document ({count} pages)"
    );
    Ok(index)
}

pub fn inspect_pdf(path: &Path) -> Result<(i32, Vec<PdfPageInfo>, Vec<TocItem>, Vec<String>)> {
    if pdfium_available() {
        let path = path.to_owned();
        return with_pdfium(move |pdfium| {
            let doc = pdfium
                .load_pdf_from_file(&path, None)
                .map_err(|e| anyhow!("open PDF {}: {e}", path.display()))?;
            let count = doc.pages().len();
            anyhow::ensure!(count > 0, "PDF contains no pages");
            let mut infos = Vec::with_capacity(count as usize);
            let mut texts = Vec::with_capacity(count as usize);
            for (idx, page) in doc.pages().iter().enumerate() {
                infos.push(PdfPageInfo {
                    page_index: idx as i32,
                    width: page.width().value.into(),
                    height: page.height().value.into(),
                });
                texts.push(page.text().map(|t| t.all()).unwrap_or_default());
            }
            let mut toc = Vec::new();
            for (i, bm) in doc.bookmarks().iter().enumerate() {
                if let (Some(title), Some(page_idx)) = (
                    bm.title(),
                    bm.destination().and_then(|d| d.page_index().ok()),
                ) {
                    toc.push(TocItem {
                        id: format!("toc-{i}"),
                        title,
                        page_index: i32::from(page_idx),
                        level: 0,
                        children: Vec::new(),
                    });
                }
            }
            Ok((i32::from(count), infos, toc, texts))
        });
    }
    // The CLI can still index an actual PDF on a machine without a rasterizer.
    let doc =
        lopdf::Document::load(path).with_context(|| format!("open PDF {}", path.display()))?;
    anyhow::ensure!(!doc.is_encrypted(), "encrypted PDF requires a password");
    let pages = doc.get_pages();
    anyhow::ensure!(!pages.is_empty(), "PDF contains no pages");
    let mut infos = Vec::with_capacity(pages.len());
    let mut texts = Vec::with_capacity(pages.len());
    for (idx, (page_num, id)) in pages.into_iter().enumerate() {
        let (media,crop,rotation)=inherited_page_boxes(&doc,id)?;
        let [x0,y0,x1,y1]=crop.or(media).context("missing PDF page box")?;
        let (mut width,mut height)=(x1-x0,y1-y0);
        if rotation.rem_euclid(180)==90 {std::mem::swap(&mut width,&mut height);}
        infos.push(PdfPageInfo {
            page_index: idx as i32,
            width,
            height,
        });
        texts.push(doc.extract_text(&[page_num]).unwrap_or_default());
    }
    Ok((infos.len() as i32, infos, Vec::new(), texts))
}

type PageBox = [f64; 4];

/// MediaBox, CropBox and Rotate are inheritable, independently, from the nearest Pages ancestor.
fn inherited_page_boxes(doc:&lopdf::Document, mut id:lopdf::ObjectId) -> Result<(Option<PageBox>, Option<PageBox>, i64)> {
    let mut media=None;
    let mut crop=None;
    let mut rotation=None;
    let mut seen=std::collections::HashSet::new();
    loop {
        anyhow::ensure!(seen.insert(id),"cyclic PDF page tree");
        let dict=doc.get_dictionary(id)?;
        for (name,target) in [(b"MediaBox".as_slice(),&mut media),(b"CropBox".as_slice(),&mut crop)] {
            if target.is_some(){continue;}
            if let Ok(obj)=dict.get(name) {
                let values=doc.dereference(obj)?.1.as_array()?;
                anyhow::ensure!(values.len()==4,"invalid PDF page box");
                let mut n=[0.0f64;4];
                for (dest,value) in n.iter_mut().zip(values) {
                    *dest=f64::from(doc.dereference(value)?.1.as_float()?);
                    anyhow::ensure!(dest.is_finite(),"invalid PDF page box coordinate");
                }
                *target=Some([n[0].min(n[2]),n[1].min(n[3]),n[0].max(n[2]),n[1].max(n[3])]);
            }
        }
        if rotation.is_none() {
            if let Ok(v)=dict.get(b"Rotate"){rotation=Some(doc.dereference(v)?.1.as_i64()?);}
        }
        match dict.get(b"Parent"){
            Ok(parent)=>id=parent.as_reference()?,
            Err(_)=>break,
        }
    }
    Ok((media,crop,rotation.unwrap_or(0)))
}

fn native_media_box(page:&PdfPage<'_>,path:&Path,index:i32)->Result<PageBox>{
    let bounds=|b:PdfRect| [f64::from(b.left().value),f64::from(b.bottom().value),
        f64::from(b.right().value),f64::from(b.top().value)];
    let valid=|b:&PageBox| b.iter().all(|n|n.is_finite()) && b[2]>b[0] && b[3]>b[1];
    if let Some(direct)=page.boundaries().media().ok().map(|b|bounds(b.bounds)).filter(valid) {
        return Ok(direct);
    }
    // FPDFPage_GetMediaBox may only inspect the leaf. Resolving the source page tree preserves
    // the true native origin, including negative coordinates and a distinct, offset CropBox.
    let doc=lopdf::Document::load(path).with_context(||format!("read PDF page tree {}",path.display()))?;
    let number=u32::try_from(index)?.checked_add(1).context("invalid PDF page index")?;
    let id=*doc.get_pages().get(&number).context("missing PDF page")?;
    let (media,crop,_)=inherited_page_boxes(&doc,id)?;
    if let Some(rect)=media.filter(valid).or_else(||crop.filter(valid)) {return Ok(rect);}
    // Malformed but renderable documents occasionally contain neither box. Use the exact
    // effective extent chosen by the renderer instead of assuming a paper size or origin.
    page.boundaries().bounding().ok().map(|b|bounds(b.bounds)).filter(valid)
        .context("PDF page has no usable media or effective bounding box")
}

/// Renders a single PDF page offscreen via PDFium into a crisp PNG (returned as base64 + dimensions).
/// Supports dark-mode soft inversion while preserving natural color images by default.
pub fn render_pdf_page_png(
    path: &Path,
    page_index: i32,
    scale: f32,
    dark_mode: bool,
    paper_rgb: Option<[u8; 3]>,
) -> Result<PdfRenderedTile> {
    render_pdf_page_png_with_options(path, page_index, scale, dark_mode, paper_rgb, true)
}

/// Renders a single PDF page offscreen via PDFium with explicit `preserve_image_colors` toggle.
pub fn render_pdf_page_png_with_options(
    path: &Path,
    page_index: i32,
    scale: f32,
    dark_mode: bool,
    paper_rgb: Option<[u8; 3]>,
    preserve_image_colors: bool,
) -> Result<PdfRenderedTile> {
    let path = path.to_owned();
    with_pdfium(move |pdfium| {
        render_page(
            pdfium,
            &path,
            page_index,
            scale,
            dark_mode,
            paper_rgb,
            preserve_image_colors,
        )
    })
}

fn render_page(
    pdfium: &Pdfium,
    path: &Path,
    page_index: i32,
    scale: f32,
    dark_mode: bool,
    paper_rgb: Option<[u8; 3]>,
    preserve_image_colors: bool,
) -> Result<PdfRenderedTile> {
    let doc = pdfium
        .load_pdf_from_file(path, None)
        .map_err(|e| anyhow!("pdfium open {}: {e}", path.display()))?;
    let page = doc
        .pages()
        .get(checked_page_index(page_index, doc.pages().len())?)
        .map_err(|e| anyhow!("pdf page {page_index} out of range: {e}"))?;

    let w_pt = page.width().value as f64;
    let h_pt = page.height().value as f64;
    anyhow::ensure!(
        scale.is_finite() && w_pt > 0.0 && h_pt > 0.0,
        "invalid PDF render geometry"
    );
    let clamped_scale = f64::from(scale.clamp(0.35, 3.5))
        .min(8192.0 / w_pt.max(h_pt))
        .min((16_000_000.0 / (w_pt * h_pt)).sqrt());
    let target_w = (w_pt * clamped_scale).round().max(1.0) as i32;

    let render_config = PdfRenderConfig::new()
        .set_target_width(target_w)
        .render_form_data(true)
        .render_annotations(true);
    let bitmap = page
        .render_with_config(&render_config)
        .map_err(|e| anyhow!("pdfium render error: {e}"))?;
    let mut rgba = bitmap.as_image().to_rgba8();
    let (width_px, height_px) = rgba.dimensions();
    // Ask the same PDFium page and render config that produced the pixels.
    let native=|x:i32,y:i32|->Result<(f64,f64)>{
        let (x,y)=page.pixels_to_points(x,y,&render_config)
            .map_err(|e|anyhow!("cannot resolve native PDF destination: {e}"))?;
        Ok((f64::from(x.value),f64::from(y.value)))
    };
    let (e,f)=native(0,0)?;
    let (right_x,right_y)=native(i32::try_from(width_px)?,0)?;
    let (bottom_x,bottom_y)=native(0,i32::try_from(height_px)?)?;
    let display_to_page=[right_x-e,right_y-f,bottom_x-e,bottom_y-f,e,f];
    anyhow::ensure!(display_to_page.iter().all(|x|x.is_finite()),"invalid PDF destination transform");

    let paper = paper_rgb.unwrap_or(if dark_mode { [34, 34, 36] } else { [255; 3] });
    if dark_mode || paper != [255; 3] {
        apply_paper_theme(&mut rgba, paper, dark_mode, preserve_image_colors);
    }

    let mut png_bytes = Vec::new();
    let encoder = image::codecs::png::PngEncoder::new(Cursor::new(&mut png_bytes));
    encoder.write_image(&rgba, width_px, height_px, image::ExtendedColorType::Rgba8)?;

    Ok(PdfRenderedTile {
        page_index,
        width_px,
        height_px,
        page_width_pt: w_pt,
        page_height_pt: h_pt,
        display_to_page: Some(display_to_page),
        png_base64: base64::engine::general_purpose::STANDARD.encode(&png_bytes),
    })
}

/// Apply the native paper/ink endpoints in linear sRGB. For dark themes rotate
/// the chroma of the inverted image by π when the preserve-colors preference is on.
pub fn apply_paper_theme(image: &mut image::RgbaImage, paper: [u8; 3], dark: bool, preserve: bool) {
    fn linear(v: u8) -> f64 {
        let x = f64::from(v) / 255.0;
        if x <= 0.04045 {
            x / 12.92
        } else {
            ((x + 0.055) / 1.055).powf(2.4)
        }
    }
    fn encoded(x: f64) -> u8 {
        let v = if x <= 0.0031308 {
            x * 12.92
        } else {
            1.055 * x.powf(1.0 / 2.4) - 0.055
        };
        (255.0 * v.clamp(0.0, 1.0)).round() as u8
    }
    let ink = if !dark {
        [0, 0, 0]
    } else if paper == [76, 75, 78] {
        [223, 223, 226]
    } else {
        [220, 220, 224]
    };
    let domain: [f64; 256] = std::array::from_fn(|i| linear(i as u8));
    let lut: [[u8; 4097]; 3] = std::array::from_fn(|k| {
        let (lo, hi) = if dark {
            (linear(paper[k]), linear(ink[k]))
        } else {
            (linear(ink[k]), linear(paper[k]))
        };
        std::array::from_fn(|i| encoded(lo + (hi - lo) * i as f64 / 4096.0))
    });
    for pixel in image.pixels_mut() {
        let c = [
            domain[pixel[0] as usize],
            domain[pixel[1] as usize],
            domain[pixel[2] as usize],
        ];
        let y = 0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2];
        for k in 0..3 {
            let value = if !dark {
                c[k]
            } else if preserve {
                1.0 - 2.0 * y + c[k]
            } else {
                1.0 - c[k]
            };
            pixel[k] = lut[k][(value.clamp(0.0, 1.0) * 4096.0).round() as usize];
        }
    }
}

/// Convert PDFKit's bottom-left coordinates into the raster's upper-left coordinate system.
/// Source-normalized coordinates refer to the unrotated MediaBox, including its origin.
pub fn normalize_native_pdf_rect(
    path: &Path,
    page_index: i32,
    rect: CodableRect,
) -> Result<CodableRect> {
    normalize_native_pdf_rects(path, page_index, &[rect])?
        .pop()
        .context("missing PDF geometry")
}

pub fn normalize_native_pdf_rects(
    path: &Path,
    page_index: i32,
    rects: &[CodableRect],
) -> Result<Vec<CodableRect>> {
    if rects.is_empty() {
        return Ok(Vec::new());
    }
    let path = path.to_owned();
    let rects = rects.to_vec();
    with_pdfium(move |pdfium| {
        let doc = pdfium
            .load_pdf_from_file(&path, None)
            .map_err(|e| anyhow!("open PDF for geometry: {e}"))?;
        let page = doc
            .pages()
            .get(checked_page_index(page_index, doc.pages().len())?)
            .map_err(|e| anyhow!("read PDF page geometry: {e}"))?;
        let [x0,y0,x1,y1]=if rects.iter().any(|r|r.is_normalized) {
            native_media_box(&page,&path,page_index)?
        } else { [0.0,0.0,1.0,1.0] };
        let (mw,mh)=(x1-x0,y1-y0);
        let scale = 1_000_000.0 / f64::from(page.width().value.max(page.height().value)).max(1.0);
        let w = (f64::from(page.width().value) * scale).round().max(1.0) as i32;
        let h = (f64::from(page.height().value) * scale).round().max(1.0) as i32;
        let config = PdfRenderConfig::new().set_target_size(w, h);
        rects
            .into_iter()
            .map(|r| {
                anyhow::ensure!(
                    [r.x, r.y, r.width, r.height].iter().all(|n| n.is_finite()),
                    "invalid native PDF coordinates"
                );
                let (x, y, dx, dy) = if r.is_normalized {
                    (x0 + r.x * mw, y0 + r.y * mh, r.width * mw, r.height * mh)
                } else {
                    (r.x, r.y, r.width, r.height)
                };
                let mut left = w;
                let mut top = h;
                let mut right = 0;
                let mut bottom = 0;
                for (x, y) in [(x, y), (x + dx, y), (x, y + dy), (x + dx, y + dy)] {
                    let (x, y) = page
                        .points_to_pixels(
                            PdfPoints::new(x as f32),
                            PdfPoints::new(y as f32),
                            &config,
                        )
                        .map_err(|e| anyhow!("transform native PDF bounds: {e}"))?;
                    left = left.min(x.clamp(0, w));
                    top = top.min(y.clamp(0, h));
                    right = right.max(x.clamp(0, w));
                    bottom = bottom.max(y.clamp(0, h));
                }
                Ok(CodableRect {
                    x: f64::from(left) / f64::from(w),
                    y: f64::from(top) / f64::from(h),
                    width: f64::from(right - left) / f64::from(w),
                    height: f64::from(bottom - top) / f64::from(h),
                    is_normalized: true,
                })
            })
            .collect()
    })
}

/// Export normalized upper-left viewport coordinates as unrotated PDFKit points.
/// Already-absolute PDFKit coordinates can coexist with migrated records in one package.
pub fn denormalize_native_pdf_rects(
    path: &Path,
    page_index: i32,
    rects: &[CodableRect],
) -> Result<Vec<CodableRect>> {
    if rects.is_empty() {
        return Ok(Vec::new());
    }
    let path = path.to_owned();
    let rects = rects.to_vec();
    with_pdfium(move |pdfium| {
        let doc = pdfium
            .load_pdf_from_file(&path, None)
            .map_err(|e| anyhow!("open PDF for native export: {e}"))?;
        let page = doc
            .pages()
            .get(checked_page_index(page_index, doc.pages().len())?)
            .map_err(|e| anyhow!("read PDF page geometry: {e}"))?;
        let scale = 1_000_000.0 / f64::from(page.width().value.max(page.height().value)).max(1.0);
        let w = (f64::from(page.width().value) * scale).round().max(1.0) as i32;
        let h = (f64::from(page.height().value) * scale).round().max(1.0) as i32;
        let config = PdfRenderConfig::new().set_target_size(w, h);
        rects
            .into_iter()
            .map(|r| {
                anyhow::ensure!(
                    [r.x, r.y, r.width, r.height].iter().all(|n| n.is_finite()),
                    "invalid viewport coordinates"
                );
                if !r.is_normalized {
                    return Ok(r);
                }
                let x0 = r.x;
                let y0 = r.y;
                let x1 = r.x + r.width;
                let y1 = r.y + r.height;
                let mut left = f64::INFINITY;
                let mut bottom = f64::INFINITY;
                let mut right = f64::NEG_INFINITY;
                let mut top = f64::NEG_INFINITY;
                for (x, y) in [(x0, y0), (x1, y0), (x0, y1), (x1, y1)] {
                    let px = (x.clamp(0., 1.) * f64::from(w)).round() as i32;
                    let py = (y.clamp(0., 1.) * f64::from(h)).round() as i32;
                    let (x, y) = page
                        .pixels_to_points(px, py, &config)
                        .map_err(|e| anyhow!("map upper-left viewport to native PDF: {e}"))?;
                    let (x, y) = (f64::from(x.value), f64::from(y.value));
                    left = left.min(x);
                    right = right.max(x);
                    bottom = bottom.min(y);
                    top = top.max(y);
                }
                Ok(CodableRect {
                    x: left,
                    y: bottom,
                    width: right - left,
                    height: top - bottom,
                    is_normalized: false,
                })
            })
            .collect()
    })
}

/// Convert an upper-left viewport anchor back into Swift's unrotated MediaBox fractions.
pub fn native_anchor_from_viewport(
    path: &Path,
    page_index: i32,
    point: crate::models::CodablePoint,
) -> Result<crate::models::CodablePoint> {
    anyhow::ensure!(
        point.x.is_finite() && point.y.is_finite(),
        "invalid note anchor"
    );
    let path = path.to_owned();
    with_pdfium(move |pdfium| {
        let doc = pdfium
            .load_pdf_from_file(&path, None)
            .map_err(|e| anyhow!("open PDF for native anchor: {e}"))?;
        let page = doc
            .pages()
            .get(checked_page_index(page_index, doc.pages().len())?)
            .map_err(|e| anyhow!("read PDF page: {e}"))?;
        let [x0,y0,x1,y1]=native_media_box(&page,&path,page_index)?;
        let (mw,mh)=(x1-x0,y1-y0);
        let scale = 1_000_000. / f64::from(page.width().value.max(page.height().value)).max(1.);
        let w = (f64::from(page.width().value) * scale).round().max(1.) as i32;
        let h = (f64::from(page.height().value) * scale).round().max(1.) as i32;
        let (x, y) = page
            .pixels_to_points(
                (point.x.clamp(0., 1.) * f64::from(w)).round() as i32,
                (point.y.clamp(0., 1.) * f64::from(h)).round() as i32,
                &PdfRenderConfig::new().set_target_size(w, h),
            )
            .map_err(|e| anyhow!("map note anchor to native PDF: {e}"))?;
        Ok(crate::models::CodablePoint {
            x: ((f64::from(x.value) - x0) / mw).clamp(0., 1.),
            y: ((f64::from(y.value) - y0) / mh).clamp(0., 1.),
        })
    })
}

pub(crate) fn viewport_size(path:&Path,index:i32)->Result<(f64,f64)>{
    let path=path.to_owned();
    with_pdfium(move |pdfium|{
        let doc=pdfium.load_pdf_from_file(&path,None).map_err(|e|anyhow!("open PDF for geometry: {e}"))?;
        let page=doc.pages().get(checked_page_index(index,doc.pages().len())?).map_err(|e|anyhow!("open PDF page: {e}"))?;
        let (w,h)=(f64::from(page.width().value),f64::from(page.height().value));
        anyhow::ensure!(w>0.&&h>0.,"empty PDF viewport");Ok((w,h))
    })
}

/// PDFium maps cropped and rotated page points into the same upper-left device space as the bitmap.
pub fn extract_pdf_page_spans(path: &Path, page_index: i32) -> Result<Vec<PdfTextSpan>> {
    extract_page_text_boxes(path, page_index, false)
}

/// Visible glyphs in PDFium text order, with tight normalized upper-left bounds.
/// A character clipped by the source CropBox cannot be selected in full.
pub fn extract_pdf_page_glyphs(path: &Path, page_index: i32) -> Result<Vec<PdfTextSpan>> {
    extract_page_text_boxes(path, page_index, true)
}

fn extract_page_text_boxes(path: &Path, page_index: i32, glyphs: bool) -> Result<Vec<PdfTextSpan>> {
    let path = path.to_owned();
    with_pdfium(move |pdfium| {
        let doc = pdfium
            .load_pdf_from_file(&path, None)
            .map_err(|e| anyhow!("open PDF: {e}"))?;
        let page = doc
            .pages()
            .get(checked_page_index(page_index, doc.pages().len())?)
            .map_err(|e| anyhow!("open PDF page: {e}"))?;
        let scale = 1_000_000.0 / f64::from(page.width().value.max(page.height().value)).max(1.0);
        let width = (f64::from(page.width().value) * scale).round().max(1.0) as i32;
        let height = (f64::from(page.height().value) * scale).round().max(1.0) as i32;
        let config = PdfRenderConfig::new().set_target_size(width, height);
        let text = page.text().map_err(|e| anyhow!("extract PDF text: {e}"))?;
        let mut spans = Vec::new();
        let lines=(!glyphs).then(||line_bounds::PageLines::new(&text));
        let mut append = |value: String, b: PdfRect| -> Result<()> {
            let mut xs = [0; 4];
            let mut ys = [0; 4];
            for (i, (x, y)) in [(b.left(), b.bottom()), (b.left(), b.top()),
                                    (b.right(), b.top()), (b.right(), b.bottom())].into_iter().enumerate() {
                let (x, y) = page.points_to_pixels(x, y, &config)
                    .map_err(|e| anyhow!("map PDF text bounds: {e}"))?;
                if glyphs && (!(0..=width).contains(&x) || !(0..=height).contains(&y)) {
                    return Ok(());
                }
                xs[i] = x.clamp(0, width); ys[i] = y.clamp(0, height);
            }
            let (left, right) = (*xs.iter().min().unwrap(), *xs.iter().max().unwrap());
            let (top, bottom) = (*ys.iter().min().unwrap(), *ys.iter().max().unwrap());
            if right > left && bottom > top {
                let (line_bounds,writing_direction)=lines.as_ref().map(|lines|lines.measure(b,&page,&config,width,height)).unwrap_or_default();
                spans.push(PdfTextSpan {
                    text: value,
                    line_bounds,
                    writing_direction,
                    x: f64::from(left) / f64::from(width),
                    y: f64::from(top) / f64::from(height),
                    width: f64::from(right - left) / f64::from(width),
                    height: f64::from(bottom - top) / f64::from(height),
                });
            }
            Ok(())
        };
        if glyphs {
            let mut lead: Option<(u32,Option<PdfRect>)> = None;
            for ch in text.chars().iter() {
                let scalar = ch.unicode_value();
                let mut bounds = ch.tight_bounds().ok().filter(|r| r.width().value > 0. && r.height().value > 0.)
                    .or_else(|| ch.loose_bounds().ok());
                // PDFium can return the UTF-16 code units separately for a ToUnicode ligature.
                if (0xd800..=0xdbff).contains(&scalar) {lead=Some((scalar,bounds));continue;}
                let previous=lead.take();
                let scalar=if (0xdc00..=0xdfff).contains(&scalar) {
                    let Some((high,first))=previous else{continue;};
                    bounds=match (first,bounds) {
                        (Some(a),Some(b))=>Some(PdfRect::new_from_values(a.bottom().value.min(b.bottom().value),a.left().value.min(b.left().value),a.top().value.max(b.top().value),a.right().value.max(b.right().value))),
                        (a,b)=>a.or(b),
                    };
                    0x10000+((high-0xd800)<<10)+(scalar-0xdc00)
                }else{scalar};
                if let (Some(value),Some(bounds))=(char::from_u32(scalar).filter(|c|!c.is_control()),bounds){
                    append(value.to_string(), bounds)?;
                }
            }
        } else {
            for seg in text.segments().iter() {
                let value = seg.text();
                if !value.trim().is_empty() {
                    append(value, seg.bounds())?;
                }
            }
        }
        Ok(spans)
    })
}

/// Renders page 0 as a thumbnail PNG to disk for crisp library cover previews.
pub fn generate_pdf_cover_thumbnail(pdf_path: &Path, out_png: &Path) -> Result<()> {
    let tile = render_pdf_page_png(pdf_path, 0, 0.45, false, None)?;
    let bytes = base64::engine::general_purpose::STANDARD.decode(&tile.png_base64)?;
    if let Some(p) = out_png.parent() {
        std::fs::create_dir_all(p)?;
    }
    std::fs::write(out_png, bytes)?;
    Ok(())
}

/// Generates a real multi-page A4 vector PDF notebook (blank | dotted | grid | ruled) in pure Rust.
pub fn generate_blank_notebook_pdf(out_path: &Path, paper_style: &str, pages: usize) -> Result<()> {
    use lopdf::{content::Content, content::Operation, dictionary, Document, Object, Stream};

    let page_count = pages.clamp(1, 500);
    let mut doc = Document::with_version("1.5");
    let pages_id = doc.new_object_id();
    let mut page_ids = Vec::with_capacity(page_count);

    for _ in 0..page_count {
        let mut ops: Vec<Operation> = Vec::new();
        ops.push(Operation::new(
            "RG",
            vec![0.84.into(), 0.86.into(), 0.90.into()],
        ));
        ops.push(Operation::new("w", vec![0.5.into()]));

        match paper_style.to_ascii_lowercase().as_str() {
            "ruled" => {
                let mut y = 760.0;
                while y >= 60.0 {
                    ops.push(Operation::new("m", vec![48.0.into(), y.into()]));
                    ops.push(Operation::new("l", vec![547.0.into(), y.into()]));
                    ops.push(Operation::new("S", vec![]));
                    y -= 24.0;
                }
            }
            "grid" => {
                let mut x = 48.0;
                while x <= 548.0 {
                    ops.push(Operation::new("m", vec![x.into(), 56.0.into()]));
                    ops.push(Operation::new("l", vec![x.into(), 786.0.into()]));
                    ops.push(Operation::new("S", vec![]));
                    x += 20.0;
                }
                let mut y = 56.0;
                while y <= 786.0 {
                    ops.push(Operation::new("m", vec![48.0.into(), y.into()]));
                    ops.push(Operation::new("l", vec![548.0.into(), y.into()]));
                    ops.push(Operation::new("S", vec![]));
                    y += 20.0;
                }
            }
            "dotted" => {
                ops.push(Operation::new(
                    "rg",
                    vec![0.75.into(), 0.78.into(), 0.82.into()],
                ));
                let mut x = 48.0;
                while x <= 548.0 {
                    let mut y = 60.0;
                    while y <= 780.0 {
                        ops.push(Operation::new(
                            "re",
                            vec![x.into(), y.into(), 1.2.into(), 1.2.into()],
                        ));
                        ops.push(Operation::new("f", vec![]));
                        y += 20.0;
                    }
                    x += 20.0;
                }
            }
            _ => {}
        }

        let content = Content { operations: ops };
        let content_id = doc.add_object(Stream::new(dictionary! {}, content.encode()?));
        let page_id = doc.add_object(dictionary! {
            "Type" => "Page",
            "Parent" => pages_id,
            "Contents" => content_id,
            "MediaBox" => vec![0.into(), 0.into(), 595.into(), 842.into()],
        });
        page_ids.push(page_id);
    }

    let kids: Vec<Object> = page_ids.iter().map(|&id| Object::Reference(id)).collect();
    doc.objects.insert(
        pages_id,
        Object::Dictionary(dictionary! {
            "Type" => "Pages",
            "Kids" => kids,
            "Count" => page_count as i64,
        }),
    );
    let catalog_id = doc.add_object(dictionary! {
        "Type" => "Catalog",
        "Pages" => pages_id,
    });
    doc.trailer.set("Root", catalog_id);
    if let Some(p) = out_path.parent() {
        std::fs::create_dir_all(p)?;
    }
    doc.save(out_path)?;
    Ok(())
}

/// Builds a materialized virtual PDF by picking & reordering pages from one or more source PDFs.
pub fn materialize_virtual_pdf(
    layout: &VirtualPdfLayout,
    doc_paths: &std::collections::HashMap<String, PathBuf>,
    out_path: &Path,
) -> Result<i32> {
    if layout.pages.is_empty() {
        return Err(anyhow!("virtual PDF layout has no pages"));
    }
    anyhow::ensure!(
        layout.pages.len() <= usize::from(u16::MAX),
        "virtual PDF exceeds the supported page count"
    );
    annotated_export::ensure_distinct(out_path, &doc_paths.values().cloned().collect::<Vec<_>>())?;
    let layout = layout.clone();
    let doc_paths = doc_paths.clone();
    let out_path = out_path.to_owned();
    with_pdfium(move |pdfium| copy_virtual_pages(pdfium, &layout, &doc_paths, &out_path))
}

fn copy_virtual_pages(
    pdfium: &Pdfium,
    layout: &VirtualPdfLayout,
    doc_paths: &std::collections::HashMap<String, PathBuf>,
    out_path: &Path,
) -> Result<i32> {
    let mut dest = pdfium
        .create_new_pdf()
        .map_err(|e| anyhow!("create virtual pdf: {e}"))?;
    let mut loaded: std::collections::HashMap<String, PdfDocument<'_>> =
        std::collections::HashMap::new();
    for vp in &layout.pages {
        if !loaded.contains_key(&vp.document_id) {
            let p = doc_paths
                .get(&vp.document_id)
                .ok_or_else(|| anyhow!("missing source document {}", vp.document_id))?;
            let src = pdfium
                .load_pdf_from_file(p, None)
                .map_err(|e| anyhow!("open source pdf {}: {e}", p.display()))?;
            loaded.insert(vp.document_id.clone(), src);
        }
        let src = loaded.get(&vp.document_id).unwrap();
        let one_based = u32::from(checked_page_index(vp.page_index, src.pages().len())?) + 1;
        let range = format!("{one_based}");
        let insert_at = dest.pages().len();
        dest.pages_mut()
            .copy_pages_from_document(src, &range, insert_at)
            .map_err(|e| anyhow!("copy virtual page: {e}"))?;
    }
    let parent = out_path
        .parent()
        .filter(|p| !p.as_os_str().is_empty())
        .unwrap_or(Path::new("."));
    std::fs::create_dir_all(parent)?;
    let mut stage = tempfile::NamedTempFile::new_in(parent)?;
    dest.save_to_writer(stage.as_file_mut())
        .map_err(|e| anyhow!("save virtual PDF: {e}"))?;
    stage.as_file().sync_all()?;
    stage.persist(out_path).context("publish virtual PDF")?;
    Ok(dest.pages().len() as i32)
}
