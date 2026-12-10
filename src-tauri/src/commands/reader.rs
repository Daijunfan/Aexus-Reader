use super::{db_work, map_err, toc_edit::map_toc_error, AppState, CmdResult};
use aexus_core::epub_engine::ParsedEpub;
use aexus_core::import::import_local_document;
use aexus_core::models::{AexusDocument, CodableRect, ThemePreset, TocItem, VirtualPdfLayout};
use aexus_core::ocr::OcrResult;
use aexus_core::pdf_engine::{
    extract_pdf_page_spans, render_pdf_page_png_with_priority, PdfRenderedTile, PdfTextSpan,
};
use aexus_core::preferences::PreferenceCatalog;
use aexus_core::toc::TocEditResult;
use aexus_core::tokens::theme_palette;
use aexus_core::AexusDatabase;
use base64::Engine as _;
use std::io::Read;
use std::path::Path;
use tauri::State;

const MAX_MEDIA_PREVIEW_BYTES: u64 = 48 * 1024 * 1024;

fn document(db: &AexusDatabase, id: &str) -> CmdResult<AexusDocument> {
    db.get_document(id).map_err(map_err)?.ok_or_else(|| "document not found".to_owned())
}

#[tauri::command]
pub async fn import_document(
    state: State<'_, AppState>,
    path: String,
    folder_id: Option<String>,
) -> CmdResult<AexusDocument> {
    db_work(state, move |db| import_local_document(db, Path::new(&path), folder_id).map_err(map_err)).await
}

#[tauri::command]
pub async fn create_blank_notebook(
    state: State<'_, AppState>,
    title: String,
    paper_style: String,
    pages: usize,
    folder_id: Option<String>,
) -> CmdResult<AexusDocument> {
    db_work(state, move |db| {
        aexus_core::reader::create_blank_notebook(db, title, &paper_style, pages, folder_id)
            .map_err(map_err)
    }).await
}

#[tauri::command]
pub async fn render_pdf_page(
    state: State<'_, AppState>,
    document_id: String,
    page_index: i32,
    scale: f32,
    theme: ThemePreset,
    background: Option<bool>,
) -> CmdResult<PdfRenderedTile> {
    db_work(state, move |db| {
        let doc = document(db, &document_id)?;
        let pal = theme_palette(theme);
        let paper_rgb = parse_hex_rgb(pal.reader_paper_background);
        let preserve_images = PreferenceCatalog::get(db, "reader.preserve-image-colors")
            .map_err(map_err)?
            .map(|v| v != "false")
            .unwrap_or(true);
        render_pdf_page_png_with_priority(
            Path::new(&doc.file_path),
            page_index,
            scale,
            pal.is_dark,
            paper_rgb,
            preserve_images,
            background.unwrap_or(false),
        )
        .map_err(map_err)
    }).await
}

#[tauri::command]
pub async fn get_pdf_text_spans(
    state: State<'_, AppState>,
    document_id: String,
    page_index: i32,
) -> CmdResult<Vec<PdfTextSpan>> {
    db_work(state, move |db| {
        let doc = document(db, &document_id)?;
        extract_pdf_page_spans(Path::new(&doc.file_path), page_index).map_err(map_err)
    }).await
}

#[tauri::command]
pub async fn get_document_search_index(
    state: State<'_, AppState>,
    document_id: String,
) -> CmdResult<Vec<aexus_core::db::IndexedReaderPage>> {
    db_work(state, move |db| db.get_document_search_index(&document_id).map_err(map_err)).await
}

#[tauri::command]
pub async fn get_source_toc(
    state: State<'_, AppState>,
    document_id: String,
) -> CmdResult<Vec<TocItem>> {
    db_work(state, move |db| {
        let doc = document(db, &document_id)?;
        aexus_core::toc::load_source_toc(db, &doc).map_err(map_err)
    }).await
}

#[tauri::command]
pub async fn get_effective_toc(
    state: State<'_, AppState>,
    document_id: String,
) -> CmdResult<Vec<TocItem>> {
    db_work(state, move |db| {
        let doc = document(db, &document_id)?;
        aexus_core::toc::effective_toc(db, &doc).map_err(map_err)
    }).await
}

#[tauri::command]
pub async fn insert_toc_item(
    state: State<'_, AppState>,
    document_id: String,
    expected_updated_at: f64,
    title: String,
    page_index: i32,
) -> CmdResult<TocEditResult> {
    db_work(state, move |db| {
        aexus_core::toc::insert_toc_item(db, &document_id, expected_updated_at, title, page_index)
            .map_err(map_toc_error)
    }).await
}

#[tauri::command]
pub async fn reset_toc(
    state: State<'_, AppState>,
    document_id: String,
    expected_updated_at: f64,
) -> CmdResult<TocEditResult> {
    db_work(state, move |db| {
        aexus_core::toc::reset_toc(db, &document_id, expected_updated_at).map_err(map_toc_error)
    }).await
}

#[tauri::command]
pub async fn get_epub_content(state: State<'_, AppState>, document_id: String) -> CmdResult<ParsedEpub> {
    db_work(state, move |db| db.read_epub_book(&document_id).map_err(map_err)).await
}

#[tauri::command]
pub async fn get_markdown_content(state: State<'_, AppState>, document_id: String) -> CmdResult<String> {
    db_work(state, move |db| {
        aexus_core::reader::get_markdown_content(db, &document_id).map_err(map_err)
    }).await
}

#[tauri::command]
pub async fn run_ocr_on_region(
    state: State<'_, AppState>, document_id: String, page_index: i32, rect: CodableRect,
) -> CmdResult<OcrResult> {
    db_work(state, move |db| {
        aexus_core::reader::run_ocr_on_region(db, &document_id, page_index, rect).map_err(map_err)
    }).await
}

#[tauri::command]
pub async fn create_virtual_pdf(
    state: State<'_, AppState>,
    title: String,
    layout: VirtualPdfLayout,
) -> CmdResult<AexusDocument> {
    db_work(state, move |db| {
        aexus_core::reader::create_virtual_pdf(db, title, layout).map_err(map_err)
    }).await
}

#[tauri::command]
pub async fn read_media_base64(state: State<'_, AppState>, path: String) -> CmdResult<String> {
    db_work(state, move |db| {
        let file = Path::new(&path).canonicalize().map_err(map_err)?;
        let owned = [db.managed_documents_dir(), db.media_dir()].iter()
            .filter_map(|root| root.canonicalize().ok()).any(|root| file.starts_with(root));
        if !owned {
            // Native imports may still point to an external document or its registered cover.
            let documents = db.list_documents(true).map_err(map_err)?;
            let registered = documents.iter().flat_map(|d| std::iter::once(&d.file_path).chain(d.cover_image_path.as_ref()))
                .any(|name| Path::new(name).canonicalize().is_ok_and(|p| p == file));
            if !registered { return Err("文件不属于当前资料库".into()); }
        }
        let source = std::fs::File::open(&file).map_err(map_err)?;
        let metadata = source.metadata().map_err(map_err)?;
        if !metadata.is_file() || metadata.len() > MAX_MEDIA_PREVIEW_BYTES {
            return Err("媒体预览超出大小限制，请使用原文播放器".into());
        }
        // Enforce the same limit while reading a file that may still be growing.
        let mut bytes = Vec::with_capacity(metadata.len() as usize);
        source.take(MAX_MEDIA_PREVIEW_BYTES + 1).read_to_end(&mut bytes).map_err(map_err)?;
        if bytes.len() as u64 > MAX_MEDIA_PREVIEW_BYTES {
            return Err("媒体预览超出大小限制，请使用原文播放器".into());
        }
        let ext = file.extension().and_then(|s| s.to_str()).unwrap_or("").to_ascii_lowercase();
        let mime = match image::guess_format(&bytes).ok() {
            Some(image::ImageFormat::Png) => "image/png",
            Some(image::ImageFormat::Jpeg) => "image/jpeg",
            Some(image::ImageFormat::Gif) => "image/gif",
            Some(image::ImageFormat::WebP) => "image/webp",
            Some(image::ImageFormat::Bmp) => "image/bmp",
            Some(image::ImageFormat::Tiff) => "image/tiff",
            _ => match ext.as_str() {
                "mp4" | "m4v" => "video/mp4", "mov" => "video/quicktime", "webm" => "video/webm",
                "mp3" => "audio/mpeg", "m4a" => "audio/mp4", "wav" => "audio/wav", "ogg" => "audio/ogg",
                "heic" => "image/heic",
                _ => return Err("不支持的媒体内容".into()),
            },
        };
        let prefix = format!("data:{mime};base64,");
        let mut data_url = String::with_capacity(prefix.len() + bytes.len().div_ceil(3) * 4);
        data_url.push_str(&prefix);
        base64::engine::general_purpose::STANDARD.encode_string(&bytes, &mut data_url);
        Ok(data_url)
    }).await
}

fn parse_hex_rgb(hex: &str) -> Option<[u8; 3]> {
    let clean = hex.trim().trim_start_matches('#');
    if clean.len() != 6 || !clean.is_ascii() {
        return None;
    }
    let rgb = u32::from_str_radix(clean, 16).ok()?.to_be_bytes();
    Some([rgb[1], rgb[2], rgb[3]])
}

#[tauri::command]
pub async fn get_bookmark_note(
    state: State<'_, AppState>,
    document_id: String,
    page_index: i32,
) -> CmdResult<Option<String>> {
    db_work(state, move |db| {
        db.bookmark_note(&document_id, page_index).map_err(map_err)
    })
    .await
}

#[tauri::command]
pub async fn set_bookmark_note(
    state: State<'_, AppState>,
    document_id: String,
    page_index: i32,
    value: String,
) -> CmdResult<String> {
    db_work(state, move |db| {
        db.set_bookmark_note(&document_id, page_index, &value)
            .map_err(map_err)
    })
    .await
}
