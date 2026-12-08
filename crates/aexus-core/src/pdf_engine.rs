use crate::models::{TocItem, VirtualPdfLayout};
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

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PdfTextSpan {
    pub text: String,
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

pub fn pdfium_available() -> bool {
    bind_pdfium().is_ok()
}

pub fn inspect_pdf(path: &Path) -> Result<(i32, Vec<PdfPageInfo>, Vec<TocItem>, Vec<String>)> {
    if let Ok(pdfium) = bind_pdfium() {
        if let Ok(doc) = pdfium.load_pdf_from_file(path, None) {
            let count = doc.pages().len() as i32;
            let mut infos = Vec::with_capacity(count as usize);
            let mut page_texts = Vec::with_capacity(count as usize);
            for (idx, page) in doc.pages().iter().enumerate() {
                infos.push(PdfPageInfo {
                    page_index: idx as i32,
                    width: page.width().value as f64,
                    height: page.height().value as f64,
                });
                let txt = page.text().map(|t| t.all()).unwrap_or_default();
                page_texts.push(txt);
            }
            let mut toc = Vec::new();
            for (i, bm) in doc.bookmarks().iter().enumerate() {
                if let Some(title) = bm.title() {
                    let page_idx = bm
                        .destination()
                        .and_then(|d| d.page_index().ok())
                        .unwrap_or(0) as i32;
                    toc.push(TocItem {
                        id: format!("toc-{i}"),
                        title,
                        page_index: page_idx,
                        level: 0,
                        children: Vec::new(),
                    });
                }
            }
            return Ok((count.max(1), infos, toc, page_texts));
        }
    }

    // Pure-Rust lopdf fallback for headless environments without PDFium binary
    let doc = lopdf::Document::load(path).with_context(|| format!("load pdf {}", path.display()))?;
    let pages = doc.get_pages();
    let count = pages.len().max(1) as i32;
    let mut infos = Vec::with_capacity(count as usize);
    let mut texts = Vec::with_capacity(count as usize);
    for idx in 0..count {
        let pno = (idx + 1) as u32;
        infos.push(PdfPageInfo {
            page_index: idx,
            width: 595.0,
            height: 842.0,
        });
        let text = doc.extract_text(&[pno]).unwrap_or_default();
        texts.push(text);
    }
    Ok((count, infos, Vec::new(), texts))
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
    let pdfium = bind_pdfium()?;
    let doc = pdfium
        .load_pdf_from_file(path, None)
        .map_err(|e| anyhow!("pdfium open {}: {e}", path.display()))?;
    let page = doc
        .pages()
        .get(page_index.max(0) as u16)
        .map_err(|e| anyhow!("pdf page {page_index} out of range: {e}"))?;

    let w_pt = page.width().value as f64;
    let h_pt = page.height().value as f64;
    let clamped_scale = scale.clamp(0.35, 3.5);
    let target_w = ((w_pt as f32) * clamped_scale).round().max(120.0) as i32;

    let render_config = PdfRenderConfig::new()
        .set_target_width(target_w)
        .render_form_data(true)
        .render_annotations(true);
    let bitmap = page
        .render_with_config(&render_config)
        .map_err(|e| anyhow!("pdfium render error: {e}"))?;
    let mut rgba = bitmap.as_image().to_rgba8();
    let (width_px, height_px) = rgba.dimensions();

    if dark_mode {
        let paper = paper_rgb.unwrap_or([34, 34, 36]);
        let ink = [220u8, 220, 224];
        for px in rgba.pixels_mut() {
            let [r, g, b, a] = px.0;
            if a == 0 {
                continue;
            }
            let max_c = r.max(g).max(b);
            let min_c = r.min(g).min(b);
            let chroma = max_c - min_c;
            // Neutral text/paper gets smooth tone-mapped dark paper inversion; vivid color graphics stay natural when enabled
            if !preserve_image_colors || chroma < 38 {
                let luma = (0.299 * r as f32 + 0.587 * g as f32 + 0.114 * b as f32) / 255.0;
                let t = 1.0 - luma; // 0 = white paper, 1 = black ink
                px.0 = [
                    (paper[0] as f32 + (ink[0] as f32 - paper[0] as f32) * t) as u8,
                    (paper[1] as f32 + (ink[1] as f32 - paper[1] as f32) * t) as u8,
                    (paper[2] as f32 + (ink[2] as f32 - paper[2] as f32) * t) as u8,
                    a,
                ];
            }
        }
    } else if let Some(paper) = paper_rgb {
        if paper != [255, 255, 255] {
            // Multiply tint paper (warm parchment / eye-care green) while keeping dark text crisp
            for px in rgba.pixels_mut() {
                let [r, g, b, a] = px.0;
                px.0 = [
                    ((r as u16 * paper[0] as u16) / 255) as u8,
                    ((g as u16 * paper[1] as u16) / 255) as u8,
                    ((b as u16 * paper[2] as u16) / 255) as u8,
                    a,
                ];
            }
        }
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
        png_base64: base64::engine::general_purpose::STANDARD.encode(&png_bytes),
    })
}

/// Extracts word/line text spans with normalized top-left coordinates for interactive text selection & highlighting.
pub fn extract_pdf_page_spans(path: &Path, page_index: i32) -> Result<Vec<PdfTextSpan>> {
    let pdfium = bind_pdfium()?;
    let doc = pdfium
        .load_pdf_from_file(path, None)
        .map_err(|e| anyhow!("pdfium open: {e}"))?;
    let page = doc
        .pages()
        .get(page_index.max(0) as u16)
        .map_err(|e| anyhow!("pdf page out of range: {e}"))?;
    let w = (page.width().value as f64).max(1.0);
    let h = (page.height().value as f64).max(1.0);

    let text = page.text().map_err(|e| anyhow!("pdf text error: {e}"))?;
    let mut spans = Vec::new();
    for seg in text.segments().iter() {
        let s = seg.text();
        if s.trim().is_empty() {
            continue;
        }
        let b = seg.bounds();
        let left = (b.left().value as f64 / w).clamp(0.0, 1.0);
        let right = (b.right().value as f64 / w).clamp(0.0, 1.0);
        // PDF origin is bottom-left; convert to normalized top-left
        let top = (1.0 - (b.top().value as f64 / h)).clamp(0.0, 1.0);
        let bottom = (1.0 - (b.bottom().value as f64 / h)).clamp(0.0, 1.0);
        spans.push(PdfTextSpan {
            text: s,
            x: left,
            y: top,
            width: (right - left).max(0.002),
            height: (bottom - top).max(0.006),
        });
    }
    Ok(spans)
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
pub fn generate_blank_notebook_pdf(
    out_path: &Path,
    paper_style: &str,
    pages: usize,
) -> Result<()> {
    use lopdf::{dictionary, content::Content, content::Operation, Document, Object, Stream};

    let page_count = pages.clamp(1, 500);
    let mut doc = Document::with_version("1.5");
    let pages_id = doc.new_object_id();
    let mut page_ids = Vec::with_capacity(page_count);

    for _ in 0..page_count {
        let mut ops: Vec<Operation> = Vec::new();
        ops.push(Operation::new("RG", vec![0.84.into(), 0.86.into(), 0.90.into()]));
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
                ops.push(Operation::new("rg", vec![0.75.into(), 0.78.into(), 0.82.into()]));
                let mut x = 48.0;
                while x <= 548.0 {
                    let mut y = 60.0;
                    while y <= 780.0 {
                        ops.push(Operation::new("re", vec![x.into(), y.into(), 1.2.into(), 1.2.into()]));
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
    let pdfium = bind_pdfium()?;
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
        let one_based = (vp.page_index.max(0) + 1) as u16;
        let range = format!("{one_based}");
        let insert_at = dest.pages().len();
        dest.pages_mut()
            .copy_pages_from_document(src, &range, insert_at)
            .map_err(|e| anyhow!("copy virtual page: {e}"))?;
    }
    if let Some(parent) = out_path.parent() {
        std::fs::create_dir_all(parent)?;
    }
    dest.save_to_file(out_path)
        .map_err(|e| anyhow!("save virtual pdf: {e}"))?;
    Ok(dest.pages().len() as i32)
}
