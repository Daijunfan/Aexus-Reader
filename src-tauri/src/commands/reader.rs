use super::{db_work, map_err, toc_edit::map_toc_error, AppState, CmdResult};
use aexus_core::epub_engine::ParsedEpub;
use aexus_core::import::import_local_document;
use aexus_core::models::{AexusDocument, ThemePreset, TocItem};
use aexus_core::pdf_engine::{
    extract_pdf_page_links, extract_pdf_page_spans, extract_pdf_pages_text_batch,
    render_pdf_page_bytes_with_priority, PdfPageLink, PdfPngTile, PdfTextSpan,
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
pub async fn create_drop_stage() -> CmdResult<String> {
    tauri::async_runtime::spawn_blocking(move || {
        let dir = std::env::temp_dir().join(format!("aexus-drop-{}", uuid::Uuid::new_v4()));
        std::fs::create_dir_all(&dir).map_err(map_err)?;
        Ok(dir.to_string_lossy().into_owned())
    })
    .await
    .map_err(map_err)?
}

fn decode_percent_utf8(raw: &str) -> String {
    let bytes = raw.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'%' && i + 2 < bytes.len() {
            if let Ok(hex) = std::str::from_utf8(&bytes[i + 1..i + 3]) {
                if let Ok(v) = u8::from_str_radix(hex, 16) {
                    out.push(v);
                    i += 3;
                    continue;
                }
            }
        }
        out.push(bytes[i]);
        i += 1;
    }
    String::from_utf8_lossy(&out).into_owned()
}

fn has_parent_dir_component(path: &Path) -> bool {
    path.components()
        .any(|c| matches!(c, std::path::Component::ParentDir))
}

fn resolve_drop_stage_dir(raw_dir: &Path) -> CmdResult<std::path::PathBuf> {
    if has_parent_dir_component(raw_dir) {
        return Err("invalid drop stage directory".into());
    }
    let canonical_temp = aexus_core::portable_path::canonicalize_portable(&std::env::temp_dir())
        .map_err(map_err)?;
    let canonical_dir = aexus_core::portable_path::canonicalize_portable(raw_dir)
        .map_err(|_| "invalid drop stage directory".to_owned())?;
    let valid_name = canonical_dir
        .file_name()
        .and_then(|s| s.to_str())
        .is_some_and(|name| name.starts_with("aexus-drop-"));
    if !canonical_dir.is_dir()
        || !valid_name
        || canonical_dir.parent() != Some(canonical_temp.as_path())
    {
        return Err("invalid drop stage directory".into());
    }
    Ok(canonical_dir)
}

fn resolve_cleanup_drop_stage(target: &Path) -> CmdResult<Option<std::path::PathBuf>> {
    if has_parent_dir_component(target) {
        return Err("invalid drop stage directory".into());
    }
    let canonical_temp = aexus_core::portable_path::canonicalize_portable(&std::env::temp_dir())
        .map_err(map_err)?;
    let Some(existing) = target.ancestors().find(|p| p.exists()) else {
        return Ok(None);
    };
    let canonical_existing =
        aexus_core::portable_path::canonicalize_portable(existing).map_err(map_err)?;
    if canonical_existing == canonical_temp {
        return Ok(None);
    }
    for ancestor in canonical_existing.ancestors() {
        let valid_name = ancestor
            .file_name()
            .and_then(|s| s.to_str())
            .is_some_and(|name| name.starts_with("aexus-drop-"));
        if valid_name
            && ancestor.is_dir()
            && ancestor.parent() == Some(canonical_temp.as_path())
        {
            return Ok(Some(ancestor.to_path_buf()));
        }
    }
    Err("invalid drop stage directory".into())
}

/// Streams raw binary file drop chunks over Tauri IPC without JSON array serialization.
#[tauri::command]
pub async fn append_drop_stage_chunk(request: tauri::ipc::Request<'_>) -> CmdResult<String> {
    let stage_dir_raw = request
        .headers()
        .get("x-stage-dir")
        .and_then(|v| v.to_str().ok())
        .map(decode_percent_utf8)
        .filter(|s| !s.is_empty())
        .ok_or_else(|| "missing x-stage-dir header".to_owned())?;
    let rel_raw = request
        .headers()
        .get("x-relative-path")
        .and_then(|v| v.to_str().ok())
        .map(decode_percent_utf8)
        .filter(|s| !s.is_empty())
        .ok_or_else(|| "missing x-relative-path header".to_owned())?;
    let append = request
        .headers()
        .get("x-append")
        .and_then(|v| v.to_str().ok())
        == Some("1");
    let bytes = match request.body() {
        tauri::ipc::InvokeBody::Raw(data) => data.clone(),
        tauri::ipc::InvokeBody::Json(_) => {
            return Err("append_drop_stage_chunk expects raw binary body".into())
        }
    };
    tauri::async_runtime::spawn_blocking(move || {
        use std::io::Write;
        let stage_dir = resolve_drop_stage_dir(Path::new(&stage_dir_raw))?;
        let mut out = stage_dir.clone();
        let mut pushed = 0usize;
        for segment in rel_raw.split(['/', '\\']) {
            if segment.is_empty() || segment == "." || segment == ".." {
                continue;
            }
            if pushed == 0
                && segment.len() == 2
                && segment.as_bytes()[0].is_ascii_alphabetic()
                && segment.as_bytes()[1] == b':'
            {
                continue;
            }
            #[cfg(windows)]
            let segment = {
                let mut clean: String = segment
                    .chars()
                    .map(|c| {
                        if matches!(c, '<' | '>' | ':' | '"' | '|' | '?' | '*') || (c as u32) < 0x20 {
                            '_'
                        } else {
                            c
                        }
                    })
                    .collect();
                while clean.ends_with('.') || clean.ends_with(' ') {
                    clean.pop();
                }
                if clean.is_empty() {
                    clean.push('_');
                }
                let stem = clean.split('.').next().unwrap_or(&clean);
                let is_reserved = matches!(
                    stem.to_ascii_uppercase().as_str(),
                    "CON" | "PRN" | "AUX" | "NUL"
                        | "COM1" | "COM2" | "COM3" | "COM4" | "COM5" | "COM6" | "COM7" | "COM8" | "COM9"
                        | "LPT1" | "LPT2" | "LPT3" | "LPT4" | "LPT5" | "LPT6" | "LPT7" | "LPT8" | "LPT9"
                );
                if is_reserved {
                    clean.insert(0, '_');
                }
                clean
            };
            out.push(segment);
            pushed += 1;
        }
        if pushed == 0 {
            out.push("dropped-file");
        }
        if let Some(parent) = out.parent() {
            std::fs::create_dir_all(parent).map_err(map_err)?;
        }
        let mut file = std::fs::OpenOptions::new()
            .create(true)
            .write(true)
            .truncate(!append)
            .append(append)
            .open(&out)
            .map_err(map_err)?;
        file.write_all(&bytes).map_err(map_err)?;
        Ok(out.to_string_lossy().into_owned())
    })
    .await
    .map_err(map_err)?
}

#[tauri::command]
pub async fn cleanup_staged_drop(path: String) -> CmdResult<()> {
    tauri::async_runtime::spawn_blocking(move || {
        if let Some(stage_dir) = resolve_cleanup_drop_stage(Path::new(&path))? {
            let _ = std::fs::remove_dir_all(&stage_dir);
        }
        Ok(())
    })
    .await
    .map_err(map_err)?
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

fn render_tile(
    db: &AexusDatabase, id: &str, page: i32, scale: f32, theme: ThemePreset, background: Option<bool>,
) -> CmdResult<std::sync::Arc<PdfPngTile>> {
    let doc = document(db, id)?;
    let pal = theme_palette(theme);
    let paper = crate::parse_hex_rgb(pal.reader_paper_background);
    let preserve = PreferenceCatalog::get(db, "reader.preserve-image-colors")
        .map_err(map_err)?.as_deref() != Some("false");
    render_pdf_page_bytes_with_priority(
        Path::new(&doc.file_path), page, scale, pal.is_dark, paper, preserve, background.unwrap_or(false),
    ).map_err(map_err)
}

// ARP1: magic, flags, signed page, pixel dimensions, point dimensions, affine, then PNG.
// Fixed-width little-endian values, no native struct padding. See src/api/pdfRaster.ts.
fn raster_payload(tile: &PdfPngTile) -> Vec<u8> {
    const HEADER: usize = 84;
    let mut bytes = Vec::with_capacity(HEADER + tile.png.len());
    bytes.extend_from_slice(b"ARP1");
    bytes.extend_from_slice(&u32::from(tile.display_to_page.is_some()).to_le_bytes());
    bytes.extend_from_slice(&tile.page_index.to_le_bytes());
    bytes.extend_from_slice(&tile.width_px.to_le_bytes());
    bytes.extend_from_slice(&tile.height_px.to_le_bytes());
    bytes.extend_from_slice(&tile.page_width_pt.to_le_bytes());
    bytes.extend_from_slice(&tile.page_height_pt.to_le_bytes());
    for value in tile.display_to_page.unwrap_or([0.0; 6]) {
        bytes.extend_from_slice(&value.to_le_bytes());
    }
    debug_assert_eq!(bytes.len(), HEADER);
    bytes.extend_from_slice(&tile.png);
    bytes
}

#[tauri::command]
pub async fn render_pdf_page_bytes(
    state: State<'_, AppState>,
    document_id: String,
    page_index: i32,
    scale: f32,
    theme: ThemePreset,
    background: Option<bool>,
) -> CmdResult<tauri::ipc::Response> {
    db_work(state, move |db| {
        let tile = render_tile(db, &document_id, page_index, scale, theme, background)?;
        Ok(tauri::ipc::Response::new(raster_payload(&tile)))
    }).await
}

#[tauri::command]
pub async fn get_pdf_page_text(
    state: State<'_, AppState>,
    document_id: String,
    page_index: i32,
) -> CmdResult<String> {
    db_work(state, move |db| {
        let doc = document(db, &document_id)?;
        let spans = extract_pdf_page_spans(Path::new(&doc.file_path), page_index).map_err(map_err)?;
        // Identical separators to the PDF text layer. Find doesn't use glyph geometry.
        let mut page = String::new();
        for (index, span) in spans.into_iter().enumerate() {
            if index > 0 { page.push('\n'); }
            page.push_str(&span.text);
        }
        Ok(page)
    }).await
}

#[tauri::command]
pub async fn get_pdf_pages_text_batch(
    state: State<'_, AppState>,
    document_id: String,
    page_indices: Vec<i32>,
) -> CmdResult<Vec<(i32, String)>> {
    db_work(state, move |db| {
        let doc = document(db, &document_id)?;
        extract_pdf_pages_text_batch(Path::new(&doc.file_path), &page_indices).map_err(map_err)
    }).await
}

#[tauri::command]
pub async fn get_epub_asset_bytes(
    state: State<'_, AppState>,
    document_id: String,
    asset_path: String,
) -> CmdResult<tauri::ipc::Response> {
    db_work(state, move |db| {
        let doc = document(db, &document_id)?;
        let (mime, data) = aexus_core::epub_engine::read_epub_asset(Path::new(&doc.file_path), &asset_path)
            .map_err(map_err)?;
        let mut payload = Vec::with_capacity(mime.len() + 1 + data.len());
        payload.extend_from_slice(mime.as_bytes());
        payload.push(0);
        payload.extend_from_slice(&data);
        Ok(tauri::ipc::Response::new(payload))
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
pub async fn get_pdf_page_links(
    state: State<'_, AppState>,
    document_id: String,
    page_index: i32,
) -> CmdResult<Vec<PdfPageLink>> {
    db_work(state, move |db| {
        let doc = document(db, &document_id)?;
        extract_pdf_page_links(Path::new(&doc.file_path), page_index).map_err(map_err)
    }).await
}

#[tauri::command]
pub async fn get_document_search_index(
    state: State<'_, AppState>,
    document_id: String,
    ocr_only: Option<bool>,
) -> CmdResult<Vec<aexus_core::db::IndexedReaderPage>> {
    db_work(state, move |db| {
        db.get_document_search_index_filtered(&document_id, ocr_only == Some(true)).map_err(map_err)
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

fn media_preview(path: &str, db: &AexusDatabase) -> CmdResult<(Vec<u8>, &'static str)> {
    let file = Path::new(path).canonicalize().map_err(map_err)?;
    let owned = [db.managed_documents_dir(), db.media_dir()].iter()
        .filter_map(|root| root.canonicalize().ok()).any(|root| file.starts_with(root));
    if !owned {
        // Native imports may still point to an external document or its registered cover.
        let registered = db.has_registered_document_path(&file).map_err(map_err)?;
        if !registered { return Err("文件不属于当前资料库".into()); }
    }
    let source = std::fs::File::open(&file).map_err(map_err)?;
    let metadata = source.metadata().map_err(map_err)?;
    if !metadata.is_file() || metadata.len() > MAX_MEDIA_PREVIEW_BYTES {
        return Err("媒体预览超出大小限制，请使用原文播放器".into());
    }
    // Enforce the same limit while reading a file that may still be growing.
    let mut bytes = Vec::with_capacity(metadata.len() as usize + 32);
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
    Ok((bytes, mime))
}

#[tauri::command]
pub async fn read_media_bytes(state: State<'_, AppState>, path: String) -> CmdResult<tauri::ipc::Response> {
    db_work(state, move |db| {
        let (mut bytes, mime) = media_preview(&path, db)?;
        // An ASCII MIME trailer avoids shifting or copying a large preview.
        bytes.extend_from_slice(mime.as_bytes());
        bytes.push(u8::try_from(mime.len()).map_err(map_err)?);
        Ok(tauri::ipc::Response::new(bytes))
    }).await
}

fn write_note_image_to_dir(data_url: &str, media_dir: &Path) -> CmdResult<String> {
    const MAX_ENCODED_BYTES: usize = 24 * 1024 * 1024;
    const MAX_EDGE: u32 = 8192;
    const MAX_PIXELS: u64 = 16_777_216;

    let encoded = data_url
        .split_once(",")
        .filter(|(header, _)| header.starts_with("data:image/") && header.ends_with(";base64"))
        .map(|(_, body)| body)
        .unwrap_or(data_url)
        .trim();
    if encoded.is_empty() || encoded.len() > MAX_ENCODED_BYTES {
        return Err("图片数据无效或超出 24MB 限制".into());
    }
    let bytes = base64::engine::general_purpose::STANDARD
        .decode(encoded)
        .map_err(|_| "无法解码图片数据".to_string())?;
    let format = image::guess_format(&bytes).map_err(|_| "不支持的图片格式".to_string())?;
    let suffix = match format {
        image::ImageFormat::Png => ".png",
        image::ImageFormat::Jpeg => ".jpg",
        image::ImageFormat::WebP => ".webp",
        image::ImageFormat::Gif => ".gif",
        image::ImageFormat::Bmp => ".png",
        _ => return Err("仅支持 PNG、JPEG、WebP 或 GIF 图片".into()),
    };
    let (width, height) = image::ImageReader::with_format(std::io::Cursor::new(&bytes), format)
        .into_dimensions()
        .map_err(|_| "无法读取图片尺寸".to_string())?;
    if width == 0
        || height == 0
        || width > MAX_EDGE
        || height > MAX_EDGE
        || u64::from(width) * u64::from(height) > MAX_PIXELS
    {
        return Err("图片分辨率超出允许范围".into());
    }
    std::fs::create_dir_all(media_dir).map_err(map_err)?;
    let mut file = tempfile::Builder::new()
        .prefix("note-")
        .suffix(suffix)
        .tempfile_in(media_dir)
        .map_err(map_err)?;
    if format == image::ImageFormat::Bmp {
        let decoded = image::load_from_memory_with_format(&bytes, format).map_err(map_err)?;
        decoded
            .write_to(file.as_file_mut(), image::ImageFormat::Png)
            .map_err(map_err)?;
    } else {
        use std::io::Write as _;
        file.as_file_mut().write_all(&bytes).map_err(map_err)?;
    }
    file.as_file().sync_all().map_err(map_err)?;
    let persisted = file.into_temp_path().keep().map_err(map_err)?;
    let canonical = aexus_core::portable_path::canonicalize_portable(&persisted).unwrap_or(persisted);
    Ok(canonical.to_string_lossy().into_owned())
}

#[tauri::command]
pub async fn save_note_image(state: State<'_, AppState>, data_url: String) -> CmdResult<String> {
    db_work(state, move |db| write_note_image_to_dir(&data_url, &db.media_dir())).await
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

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn raster_header_preserves_rotation_and_payload_offset() {
        let transform = [0.0, 842.25, -595.5, 0.0, 595.5, -12.75];
        let mut tile = PdfPngTile {
            page_index: 7, width_px: 1191, height_px: 1685,
            page_width_pt: 595.5, page_height_pt: 842.25,
            display_to_page: Some(transform), png: vec![137, 80, 78, 71, 13, 10, 26, 10],
        };
        let bytes = raster_payload(&tile);
        assert_eq!(&bytes[..4], b"ARP1");
        assert_eq!(&bytes[4..8], &1_u32.to_le_bytes());
        assert_eq!(&bytes[8..12], &7_i32.to_le_bytes());
        assert_eq!(&bytes[12..16], &1191_u32.to_le_bytes());
        assert_eq!(&bytes[16..20], &1685_u32.to_le_bytes());
        assert_eq!(&bytes[20..28], &595.5_f64.to_le_bytes());
        assert_eq!(&bytes[28..36], &842.25_f64.to_le_bytes());
        for (chunk, value) in bytes[36..84].chunks_exact(8).zip(transform) {
            assert_eq!(chunk, &value.to_le_bytes());
        }
        assert_eq!(&bytes[84..], tile.png.as_slice());
        tile.display_to_page = None;
        let bytes = raster_payload(&tile);
        assert_eq!(&bytes[4..8], &[0; 4]);
        assert_eq!(&bytes[36..84], &[0; 48]);
        assert_eq!(&bytes[84..], tile.png.as_slice());
    }

    #[test]
    fn write_note_image_persists_valid_png_and_rejects_invalid_payloads() {
        let dir = tempfile::tempdir().unwrap();
        let mut png_bytes = Vec::new();
        let img = image::RgbaImage::from_pixel(4, 3, image::Rgba([24, 120, 240, 255]));
        image::DynamicImage::ImageRgba8(img)
            .write_to(&mut std::io::Cursor::new(&mut png_bytes), image::ImageFormat::Png)
            .unwrap();
        let data_url = format!(
            "data:image/png;base64,{}",
            base64::engine::general_purpose::STANDARD.encode(&png_bytes)
        );
        let saved = write_note_image_to_dir(&data_url, dir.path()).unwrap();
        let saved_path = Path::new(&saved);
        assert!(saved_path.exists());
        assert_eq!(saved_path.extension().and_then(|s| s.to_str()), Some("png"));
        assert_eq!(std::fs::read(saved_path).unwrap(), png_bytes);
        assert!(write_note_image_to_dir("data:image/png;base64,not-a-valid-png", dir.path()).is_err());
        assert!(write_note_image_to_dir("", dir.path()).is_err());
    }

    #[test]
    fn drop_stage_guards_enforce_canonical_temp_dir_containment() {
        let valid_stage = std::env::temp_dir().join(format!("aexus-drop-test-{}", uuid::Uuid::new_v4()));
        std::fs::create_dir_all(valid_stage.join("nested")).unwrap();
        let nested_file = valid_stage.join("nested").join("sample.pdf");
        std::fs::write(&nested_file, b"pdf").unwrap();

        let resolved = resolve_drop_stage_dir(&valid_stage).unwrap();
        assert_eq!(
            resolved,
            aexus_core::portable_path::canonicalize_portable(&valid_stage).unwrap()
        );
        assert_eq!(
            resolve_cleanup_drop_stage(&nested_file).unwrap(),
            Some(resolved.clone())
        );

        let outside_root = tempfile::tempdir_in(std::env::current_dir().unwrap()).unwrap();
        let fake_stage = outside_root.path().join("aexus-drop-escape");
        std::fs::create_dir_all(&fake_stage).unwrap();
        let fake_file = fake_stage.join("secret.txt");
        std::fs::write(&fake_file, b"keep").unwrap();

        assert!(resolve_drop_stage_dir(&fake_stage).is_err());
        assert!(resolve_cleanup_drop_stage(&fake_file).is_err());
        assert!(fake_file.exists());

        let traversal = valid_stage.join("..").join("aexus-drop-traversal");
        assert!(resolve_drop_stage_dir(&traversal).is_err());
        assert!(resolve_cleanup_drop_stage(&traversal).is_err());

        let nested_stage = valid_stage.join("aexus-drop-nested");
        std::fs::create_dir_all(&nested_stage).unwrap();
        assert!(resolve_drop_stage_dir(&nested_stage).is_err());

        let _ = std::fs::remove_dir_all(&valid_stage);
        assert_eq!(resolve_cleanup_drop_stage(&valid_stage).unwrap(), None);
    }
}
