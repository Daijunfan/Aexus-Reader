use crate::AppState;
use aexus_core::backup::{
    export_library_backup, inspect_library_backup, list_backup_history, load_backup_schedule,
    restore_backup_to_directory, BackupManifest,
    BackupScheduleConfig, LibraryBackupMode,
};
use aexus_core::epub_engine::{parse_epub, ParsedEpub};
use aexus_core::exporters::{
    export_study_markdown, export_study_opkg, export_study_opml, export_study_svg,
    import_legacy_marginnotes_sqlite, import_study_package, import_xmind_as_study,
};
use aexus_core::import::{import_local_document, read_office_or_text};
use aexus_core::models::*;
use aexus_core::ocr::{run_offline_ocr, OcrResult};
use aexus_core::pdf_engine::{
    extract_pdf_page_spans, generate_blank_notebook_pdf, materialize_virtual_pdf,
    pdfium_available, render_pdf_page_png, render_pdf_page_png_with_options, PdfRenderedTile,
    PdfTextSpan,
};
use aexus_core::preferences::PreferenceCatalog;
use aexus_core::tokens::theme_palette;
use aexus_core::versions::{
    compact_versions as core_compact_versions, delete_version as core_delete_version,
    list_versions as core_list_versions, preview_version_restore,
    restore_version as core_restore_version, save_study_version, version_storage_stats,
    VersionPreviewDiff, VersionStorageStats,
};
use aexus_mind::{
    compute_sheet_layout_for_surface, parse_live_code, serialize_live_code, write_xmind_file, LiveCodeFormat,
    LiveCodeResult, Sheet, SheetLayout, Skeleton, Topic, Workbook, LIVE_CODE_TEMPLATES,
    MIND_MAP_THEMES,
};
use aexus_review::{
    compute_review_stats, FSRSv5Scheduler, Flashcard,
    ReviewAlgorithm, ReviewRating, ReviewSchedulePreview, ReviewStats,
};
use base64::Engine as _;
use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::path::PathBuf;
use tauri::State;

type CmdResult<T> = Result<T, String>;

fn map_err(e: impl std::fmt::Display) -> String {
    e.to_string()
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct BootstrapState {
    pub app_version: &'static str,
    pub platform: &'static str,
    pub pdfium_available: bool,
    pub db_path: String,
    pub theme: ThemePreset,
    pub folders: Vec<CategoryFolder>,
    pub documents: Vec<AexusDocument>,
    pub study_sets: Vec<StudySet>,
    pub stats: LibraryStats,
    pub settings: HashMap<String, String>,
    pub skeletons: Vec<SkeletonDescriptor>,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SkeletonDescriptor {
    pub key: &'static str,
    pub title: &'static str,
    pub supports_tapered: bool,
}

#[tauri::command]
pub fn get_bootstrap_state(state: State<'_, AppState>) -> CmdResult<BootstrapState> {
    let db = &state.db;
    let settings = PreferenceCatalog::values(db).map_err(map_err)?;
    let theme = settings
        .get("theme")
        .and_then(|s| ThemePreset::from_str_loose(s))
        .unwrap_or(ThemePreset::LightWhite);
    let folders = db.list_folders().map_err(map_err)?;
    let documents = db.list_documents(true).map_err(map_err)?;
    let study_sets = db.list_study_sets(true).map_err(map_err)?;
    let stats = db.library_stats().map_err(map_err)?;
    let skeletons = Skeleton::ALL
        .iter()
        .map(|s| SkeletonDescriptor {
            key: s.as_key(),
            title: s.title_zh(),
            supports_tapered: s.supports_tapered_branches(),
        })
        .collect();

    Ok(BootstrapState {
        app_version: APP_VERSION,
        platform: std::env::consts::OS,
        pdfium_available: pdfium_available(),
        db_path: db.db_path.to_string_lossy().to_string(),
        theme,
        folders,
        documents,
        study_sets,
        stats,
        settings,
        skeletons,
    })
}

#[tauri::command]
pub fn get_library_stats(state: State<'_, AppState>) -> CmdResult<LibraryStats> {
    state.db.library_stats().map_err(map_err)
}

#[tauri::command]
pub fn list_documents(
    state: State<'_, AppState>,
    include_trashed: Option<bool>,
) -> CmdResult<Vec<AexusDocument>> {
    state
        .db
        .list_documents(include_trashed.unwrap_or(false))
        .map_err(map_err)
}

#[tauri::command]
pub fn import_document(
    state: State<'_, AppState>,
    path: String,
    folder_id: Option<String>,
) -> CmdResult<AexusDocument> {
    import_local_document(&state.db, &PathBuf::from(path), folder_id).map_err(map_err)
}

#[tauri::command]
pub fn create_blank_notebook(
    state: State<'_, AppState>,
    title: String,
    paper_style: String,
    pages: usize,
    folder_id: Option<String>,
) -> CmdResult<AexusDocument> {
    let tmp = tempfile::Builder::new()
        .suffix(".pdf")
        .tempfile()
        .map_err(map_err)?;
    generate_blank_notebook_pdf(tmp.path(), &paper_style, pages).map_err(map_err)?;
    let mut doc = import_local_document(&state.db, tmp.path(), folder_id).map_err(map_err)?;
    doc.title = title;
    state.db.upsert_document(&doc).map_err(map_err)?;
    Ok(doc)
}

#[tauri::command]
pub fn update_document(state: State<'_, AppState>, mut doc: AexusDocument) -> CmdResult<AexusDocument> {
    doc.updated_at = now_millis();
    state.db.upsert_document(&doc).map_err(map_err)?;
    Ok(doc)
}

#[tauri::command]
pub fn delete_document(
    state: State<'_, AppState>,
    id: String,
    permanent: bool,
) -> CmdResult<()> {
    if permanent {
        state.db.delete_document_permanently(&id).map_err(map_err)
    } else if let Some(mut doc) = state.db.get_document(&id).map_err(map_err)? {
        doc.is_trashed = true;
        doc.updated_at = now_millis();
        state.db.upsert_document(&doc).map_err(map_err)
    } else {
        Ok(())
    }
}

#[tauri::command]
pub fn list_folders(state: State<'_, AppState>) -> CmdResult<Vec<CategoryFolder>> {
    state.db.list_folders().map_err(map_err)
}

#[tauri::command]
pub fn create_folder(
    state: State<'_, AppState>,
    name: String,
    parent_id: Option<String>,
) -> CmdResult<CategoryFolder> {
    let folder = CategoryFolder::new(name, parent_id);
    state.db.upsert_folder(&folder).map_err(map_err)?;
    Ok(folder)
}

#[tauri::command]
pub fn rename_folder(
    state: State<'_, AppState>,
    id: String,
    name: String,
) -> CmdResult<CategoryFolder> {
    let folders = state.db.list_folders().map_err(map_err)?;
    let mut folder = folders
        .into_iter()
        .find(|f| f.id == id)
        .ok_or_else(|| "folder not found".to_string())?;
    folder.name = name;
    state.db.upsert_folder(&folder).map_err(map_err)?;
    Ok(folder)
}

#[tauri::command]
pub fn patch_flashcard_text(
    state: State<'_, AppState>, card_id: String, expected: serde_json::Map<String,serde_json::Value>,
    changes: serde_json::Map<String,serde_json::Value>,
) -> CmdResult<Flashcard> {
    state.db.patch_flashcard_text(&card_id, &expected, &changes).map_err(map_err)
}

#[tauri::command]
pub fn encode_mindmap_file(workbook: Workbook, sheet_id: String, format: String, dark_mode: bool) -> CmdResult<String> {
    let sheet = workbook.sheets.iter().find(|s| s.id == sheet_id).ok_or("找不到工作表")?;
    match format.as_str() {
        "svg" => Ok(aexus_mind::export_workbook_sheet_svg(&workbook, sheet, &aexus_mind::SvgExportOptions { dark_mode, ..Default::default() })),
        "xmind" => Ok(base64::engine::general_purpose::STANDARD.encode(aexus_mind::write_xmind_bytes(&workbook).map_err(map_err)?)),
        _ => Err("不支持的脑图文件格式".into()),
    }
}

#[tauri::command]
pub fn move_folder(state: State<'_, AppState>, id: String, parent_id: Option<String>) -> CmdResult<CategoryFolder> {
    state.db.move_folder(&id, parent_id.as_deref()).map_err(map_err)
}

#[tauri::command]
pub fn delete_folder(state: State<'_, AppState>, id: String) -> CmdResult<()> {
    state.db.delete_folder(&id).map_err(map_err)
}

#[tauri::command]
pub fn list_study_sets(
    state: State<'_, AppState>,
    include_trashed: Option<bool>,
) -> CmdResult<Vec<StudySet>> {
    state
        .db
        .list_study_sets(include_trashed.unwrap_or(false))
        .map_err(map_err)
}

#[tauri::command]
pub fn create_study_set(
    state: State<'_, AppState>,
    title: String,
    document_ids: Vec<String>,
    folder_id: Option<String>,
) -> CmdResult<StudySet> {
    let mut study = StudySet::new(title.clone(), document_ids);
    study.folder_id = folder_id;
    let mut root = Topic::new(&title);
    root.style.font_size = Some(20.0);
    root.style.fill = Some("#1E304B".to_string());
    root.style.border = Some("#458FF4".to_string());
    root.style.text_color = Some("#FFFFFF".to_string());
    let mut sheet = Sheet::new(&title, root);
    sheet.skeleton = Skeleton::Tree;
    state
        .db
        .create_study_with_workbook(&study, &Workbook::single_sheet(sheet))
        .map_err(map_err)?;
    Ok(study)
}

#[tauri::command]
pub fn update_study_set(state: State<'_, AppState>, mut study: StudySet) -> CmdResult<StudySet> {
    study.updated_at = now_millis();
    state.db.upsert_study_set(&study).map_err(map_err)?;
    Ok(study)
}

#[tauri::command]
pub fn delete_study_set(
    state: State<'_, AppState>,
    id: String,
    permanent: bool,
) -> CmdResult<()> {
    if permanent {
        state.db.delete_study_set_permanently(&id).map_err(map_err)
    } else if let Some(mut s) = state.db.get_study_set(&id).map_err(map_err)? {
        s.is_trashed = true;
        s.updated_at = now_millis();
        state.db.upsert_study_set(&s).map_err(map_err)
    } else {
        Ok(())
    }
}

#[tauri::command]
pub fn render_pdf_page(
    state: State<'_, AppState>,
    document_id: String,
    page_index: i32,
    scale: f32,
    theme: ThemePreset,
) -> CmdResult<PdfRenderedTile> {
    let doc = state
        .db
        .get_document(&document_id)
        .map_err(map_err)?
        .ok_or_else(|| "document not found".to_string())?;
    let pal = theme_palette(theme);
    let paper_rgb = parse_hex_rgb(pal.reader_paper_background);
    let preserve_images = PreferenceCatalog::get(&state.db, "reader.preserve-image-colors")
        .map_err(map_err)?
        .map(|v| v != "false")
        .unwrap_or(true);
    render_pdf_page_png_with_options(
        &PathBuf::from(&doc.file_path),
        page_index,
        scale,
        pal.is_dark,
        paper_rgb,
        preserve_images,
    )
    .map_err(map_err)
}

#[tauri::command]
pub fn get_pdf_text_spans(
    state: State<'_, AppState>,
    document_id: String,
    page_index: i32,
) -> CmdResult<Vec<PdfTextSpan>> {
    let doc = state
        .db
        .get_document(&document_id)
        .map_err(map_err)?
        .ok_or_else(|| "document not found".to_string())?;
    extract_pdf_page_spans(&PathBuf::from(&doc.file_path), page_index).map_err(map_err)
}

#[tauri::command]
pub fn get_epub_content(state: State<'_, AppState>, document_id: String) -> CmdResult<ParsedEpub> {
    let doc = state
        .db
        .get_document(&document_id)
        .map_err(map_err)?
        .ok_or_else(|| "document not found".to_string())?;
    parse_epub(&PathBuf::from(&doc.file_path)).map_err(map_err)
}

#[tauri::command]
pub fn get_markdown_content(state: State<'_, AppState>, document_id: String) -> CmdResult<String> {
    let doc = state
        .db
        .get_document(&document_id)
        .map_err(map_err)?
        .ok_or_else(|| "document not found".to_string())?;
    let p = PathBuf::from(&doc.file_path);
    let ext = p
        .extension()
        .and_then(|s| s.to_str())
        .unwrap_or("md")
        .to_ascii_lowercase();
    read_office_or_text(&p, &ext).map_err(map_err)
}

#[tauri::command]
pub fn run_ocr_on_region(
    state: State<'_, AppState>, document_id: String, page_index: i32, rect: CodableRect,
) -> CmdResult<OcrResult> {
    let doc = state.db.get_document(&document_id).map_err(map_err)?.ok_or("找不到文档")?;
    if page_index < 0 || page_index >= doc.page_count { return Err("页码超出范围".into()); }
    if ![rect.x, rect.y, rect.width, rect.height].iter().all(|v| v.is_finite()) ||
        rect.width <= 0.0 || rect.height <= 0.0 { return Err("请选择有效的 OCR 区域".into()); }
    let image = match doc.format {
        DocumentFormat::Image => image::open(&doc.file_path).map_err(map_err)?,
        DocumentFormat::Pdf => {
            let tile = render_pdf_page_png(std::path::Path::new(&doc.file_path), page_index, 2.0, false, None).map_err(map_err)?;
            let bytes = base64::engine::general_purpose::STANDARD.decode(&tile.png_base64).map_err(map_err)?;
            image::load_from_memory(&bytes).map_err(map_err)?
        }
        _ => return Err("当前文档格式没有可框选的 OCR 页面".into()),
    };
    let (w,h) = (image.width() as f64, image.height() as f64);
    let x = (rect.x.clamp(0.0,1.0) * w).floor() as u32;
    let y = (rect.y.clamp(0.0,1.0) * h).floor() as u32;
    let right = ((rect.x+rect.width).clamp(0.0,1.0) * w).ceil() as u32;
    let bottom = ((rect.y+rect.height).clamp(0.0,1.0) * h).ceil() as u32;
    if right <= x || bottom <= y { return Err("OCR 区域在页面之外".into()); }
    let directory = tempfile::tempdir().map_err(map_err)?;
    let path = directory.path().join("selection.png");
    image.crop_imm(x, y, right-x, bottom-y).save(&path).map_err(map_err)?;
    run_offline_ocr(&path).map_err(map_err)
}

#[tauri::command]
pub fn list_excerpts(
    state: State<'_, AppState>,
    study_set_id: Option<String>,
    document_id: Option<String>,
) -> CmdResult<Vec<Excerpt>> {
    state
        .db
        .list_excerpts(study_set_id.as_deref(), document_id.as_deref())
        .map_err(map_err)
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CreateExcerptInput {
    pub study_set_id: String,
    pub document_id: String,
    pub page_index: i32,
    pub text: String,
    pub color_index: i32,
    pub rects: Vec<CodableRect>,
    pub kind: Option<ExcerptKind>,
    pub media_range: Option<MediaTimeRange>,
    pub auto_add_to_mind_map: Option<bool>,
    pub image_png_base64: Option<String>,
    pub target_parent_topic_id: Option<String>,
    pub sheet_index: Option<usize>,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CreateExcerptOutput {
    pub excerpt: Excerpt,
    pub linked_topic_id: Option<String>,
}

#[tauri::command]
pub fn create_excerpt(
    state: State<'_, AppState>,
    input: CreateExcerptInput,
) -> CmdResult<CreateExcerptOutput> {
    if !(0..16).contains(&input.color_index) || input.page_index < 0 {
        return Err("页码或摘录颜色无效".into());
    }
    let mut ex = Excerpt::new(&input.study_set_id, &input.document_id, input.page_index, &input.text, input.color_index);
    ex.rects = input.rects;
    if let Some(kind) = input.kind { ex.kind = kind; }
    if let Some(range) = &input.media_range {
        if range.start_ms < 0 || range.end_ms <= range.start_ms { return Err("无效媒体时间范围".into()); }
    }
    ex.media_range = input.media_range;
    let image_file = if let Some(encoded) = input.image_png_base64 {
        let data = encoded.strip_prefix("data:image/png;base64,").unwrap_or(&encoded);
        if data.len() > 24 * 1024 * 1024 { return Err("摘录图像过大".into()); }
        let bytes = base64::engine::general_purpose::STANDARD.decode(data).map_err(map_err)?;
        if image::guess_format(&bytes).map_err(map_err)? != image::ImageFormat::Png {
            return Err("摘录图片需要 PNG 格式".into());
        }
        let reader = image::ImageReader::with_format(std::io::Cursor::new(&bytes), image::ImageFormat::Png);
        let (w, h) = reader.into_dimensions().map_err(map_err)?;
        if w == 0 || h == 0 || w > 8192 || h > 8192 || u64::from(w) * u64::from(h) > 16_777_216 {
            return Err("摘录图片尺寸超出限制".into());
        }
        let decoded = image::load_from_memory_with_format(&bytes, image::ImageFormat::Png).map_err(map_err)?;
        let mut file = tempfile::Builder::new().prefix("excerpt-").suffix(".png")
            .tempfile_in(state.db.media_dir()).map_err(map_err)?;
        decoded.write_to(file.as_file_mut(), image::ImageFormat::Png).map_err(map_err)?;
        ex.image_path = Some(file.path().to_string_lossy().into_owned());
        Some(file.into_temp_path())
    } else { None };
    let saved_image = image_file.map(|file| file.keep()).transpose().map_err(map_err)?;
    match state.db.capture_excerpt(ex, input.auto_add_to_mind_map, input.sheet_index.unwrap_or(0), input.target_parent_topic_id.as_deref()) {
        Ok(excerpt) => Ok(CreateExcerptOutput { linked_topic_id: excerpt.linked_node_id.clone(), excerpt }),
        Err(error) => {
            if let Some(path) = saved_image { let _ = std::fs::remove_file(path); }
            Err(map_err(error))
        }
    }
}

#[tauri::command]
pub fn update_excerpt(state: State<'_, AppState>, excerpt: Excerpt, expected: Option<Excerpt>) -> CmdResult<Excerpt> {
    state.db.save_excerpt_changes(&excerpt,expected.as_ref()).map_err(map_err)
}

#[tauri::command]
pub fn delete_excerpt(state: State<'_, AppState>, id: String) -> CmdResult<()> {
    state.db.delete_excerpt(&id).map_err(map_err)
}

#[tauri::command]
pub fn list_annotations(
    state: State<'_, AppState>,
    study_set_id: String,
    document_id: String,
    page_index: Option<i32>,
) -> CmdResult<Vec<PageAnnotation>> {
    state
        .db
        .list_annotations(&study_set_id, &document_id, page_index)
        .map_err(map_err)
}

#[tauri::command]
pub fn save_annotation(
    state: State<'_, AppState>,
    annotation: PageAnnotation,
) -> CmdResult<PageAnnotation> {
    state.db.upsert_annotation(&annotation).map_err(map_err)?;
    Ok(annotation)
}

#[tauri::command]
pub fn delete_annotation(state: State<'_, AppState>, id: String) -> CmdResult<()> {
    state.db.delete_annotation(&id).map_err(map_err)
}

#[tauri::command]
pub fn list_extended_notes(
    state: State<'_, AppState>,
    study_set_id: String,
    document_id: String,
) -> CmdResult<Vec<PdfExtendedNote>> {
    state
        .db
        .list_extended_notes(&study_set_id, &document_id)
        .map_err(map_err)
}

#[tauri::command]
pub fn save_extended_note(
    state: State<'_, AppState>,
    note: PdfExtendedNote,
) -> CmdResult<PdfExtendedNote> {
    state.db.save_extended_note_checked(note).map_err(map_err)
}

#[tauri::command]
pub fn delete_extended_note(state: State<'_, AppState>, id: String, expected_revision: Option<i32>) -> CmdResult<()> {
    state.db.delete_extended_note_if_revision(&id, expected_revision).map_err(map_err)
}

#[tauri::command]
pub fn create_virtual_pdf(
    state: State<'_, AppState>,
    title: String,
    layout: VirtualPdfLayout,
) -> CmdResult<AexusDocument> {
    let mut doc_paths = HashMap::new();
    for p in &layout.pages {
        if !doc_paths.contains_key(&p.document_id) {
            if let Some(d) = state.db.get_document(&p.document_id).map_err(map_err)? {
                doc_paths.insert(p.document_id.clone(), PathBuf::from(d.file_path));
            }
        }
    }
    let tmp = tempfile::Builder::new()
        .suffix(".pdf")
        .tempfile()
        .map_err(map_err)?;
    materialize_virtual_pdf(&layout, &doc_paths, tmp.path()).map_err(map_err)?;
    let mut doc = import_local_document(&state.db, tmp.path(), None).map_err(map_err)?;
    doc.title = title;
    doc.virtual_pdf = Some(layout);
    state.db.upsert_document(&doc).map_err(map_err)?;
    Ok(doc)
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct WorkbookEnvelope {
    pub revision: i64,
    pub workbook: Workbook,
}

#[tauri::command]
pub fn get_study_workbook(state: State<'_, AppState>, study_set_id: String) -> CmdResult<WorkbookEnvelope> {
    let (revision, workbook) = state.db.load_or_create_workbook(&study_set_id).map_err(map_err)?;
    Ok(WorkbookEnvelope { revision, workbook })
}

#[tauri::command]
pub fn save_study_workbook(
    state: State<'_, AppState>,
    study_set_id: String,
    workbook: Workbook,
    expected_revision: Option<i64>,
) -> CmdResult<i64> {
    state
        .db
        .save_study_workbook(&study_set_id, &workbook, expected_revision)
        .map_err(map_err)
}

#[tauri::command]
pub fn compute_mindmap_layout(
    sheet: Sheet,
    is_dark_host: bool,
    resources: Option<HashMap<String, String>>,
    host_paper: Option<String>,
    host_ink: Option<String>,
) -> CmdResult<SheetLayout> {
    Ok(compute_sheet_layout_for_surface(
        &sheet,
        is_dark_host,
        resources.as_ref(),
        host_paper.as_deref(),
        host_ink.as_deref(),
    ))
}

#[tauri::command]
pub fn serialize_mindmap_code(sheet: Sheet, format: LiveCodeFormat) -> CmdResult<String> {
    Ok(serialize_live_code(&sheet, format))
}

#[tauri::command]
pub fn parse_mindmap_code(
    code: String,
    format: LiveCodeFormat,
    base_sheet: Option<Sheet>,
) -> CmdResult<LiveCodeResult> {
    Ok(parse_live_code(&code, format, base_sheet.as_ref()))
}

#[tauri::command]
pub fn get_live_code_templates() -> CmdResult<serde_json::Value> {
    Ok(serde_json::json!({
        "templates": LIVE_CODE_TEMPLATES,
        "themes": MIND_MAP_THEMES
    }))
}

#[tauri::command]
pub fn list_flashcards(
    state: State<'_, AppState>,
    study_set_id: Option<String>,
    due_only: Option<bool>,
) -> CmdResult<Vec<Flashcard>> {
    let due_at = if due_only.unwrap_or(false) {
        Some(now_millis())
    } else {
        None
    };
    state
        .db
        .list_flashcards(study_set_id.as_deref(), due_at)
        .map_err(map_err)
}

#[tauri::command]
pub fn sync_study_flashcards(state: State<'_, AppState>, study_set_id: String) -> CmdResult<usize> {
    state
        .db
        .sync_flashcards_from_study(&study_set_id)
        .map_err(map_err)
}

#[tauri::command]
pub fn preview_flashcard_ratings(
    state: State<'_, AppState>,
    card_id: String,
) -> CmdResult<Vec<ReviewSchedulePreview>> {
    let card = state
        .db
        .get_flashcard(&card_id)
        .map_err(map_err)?
        .ok_or_else(|| "flashcard not found".to_string())?;
    let algo = PreferenceCatalog::get(&state.db, "review.algorithm")
        .map_err(map_err)?
        .and_then(|s| ReviewAlgorithm::from_str_opt(&s))
        .unwrap_or(ReviewAlgorithm::Fsrs);
    let retention = PreferenceCatalog::get(&state.db, "review.desired-retention")
        .map_err(map_err)?
        .and_then(|s| s.parse::<f64>().ok())
        .unwrap_or(0.90);
    let scheduler = FSRSv5Scheduler::new(algo, retention);
    Ok(scheduler.preview_all_ratings(&card, None, now_millis()))
}

#[tauri::command]
pub fn rate_flashcard(
    state: State<'_, AppState>,
    card_id: String,
    rating: i32,
    duration_ms: Option<i32>,
) -> CmdResult<ReviewSchedulePreview> {
    let r = ReviewRating::from_i32(rating).ok_or_else(|| "rating must be 1..4".to_string())?;
    state
        .db
        .rate_flashcard(&card_id, r, duration_ms.unwrap_or(1500))
        .map_err(map_err)
}

#[tauri::command]
pub fn undo_flashcard_rating(state: State<'_, AppState>, review_log_id: String) -> CmdResult<Flashcard> {
    state.db.undo_flashcard_rating(&review_log_id).map_err(map_err)
}

#[tauri::command]
pub fn patch_document_progress(
    state: State<'_, AppState>, document_id: String, current_page: i32, reading_progress: f64,
    media_position_milliseconds: Option<i64>,
) -> CmdResult<AexusDocument> {
    state.db.patch_document_progress(&document_id, current_page, reading_progress, media_position_milliseconds).map_err(map_err)
}

#[derive(Serialize)]
pub struct FileWorkbook {
    workbook: Workbook,
    revision: String,
}

#[tauri::command]
pub fn open_workbook_file(path: String) -> CmdResult<FileWorkbook> {
    let (workbook, revision) = aexus_core::exporters::open_workbook_file(std::path::Path::new(&path)).map_err(map_err)?;
    Ok(FileWorkbook { workbook, revision })
}

#[tauri::command]
pub fn save_workbook_file(path: String, workbook: Workbook, expected_revision: String) -> CmdResult<String> {
    aexus_core::exporters::save_workbook_file(std::path::Path::new(&path), &workbook, &expected_revision).map_err(map_err)
}

#[tauri::command]
pub fn update_flashcard(state: State<'_, AppState>, card: Flashcard) -> CmdResult<Flashcard> {
    state.db.upsert_flashcard(&card).map_err(map_err)?;
    Ok(card)
}

#[tauri::command]
pub fn list_library_categories(state: State<'_, AppState>) -> CmdResult<Vec<aexus_core::db::categories::LibraryCategory>> {
    state.db.list_library_categories().map_err(map_err)
}

#[tauri::command]
pub fn create_library_category(state: State<'_, AppState>,name:String,parent_name:Option<String>) -> CmdResult<aexus_core::db::categories::LibraryCategory> {
    state.db.create_library_category(&name,parent_name.as_deref()).map_err(map_err)
}

#[tauri::command]
pub fn apply_library_category_assignments(state: State<'_, AppState>,kind:String,ids:Vec<String>,changes:std::collections::BTreeMap<String,bool>) -> CmdResult<usize> {
    state.db.apply_library_category_assignments(&kind,&ids,&changes).map_err(map_err)
}

#[tauri::command]
pub fn list_review_logs(state: State<'_, AppState>, study_set_id: Option<String>) -> CmdResult<Vec<aexus_review::ReviewLog>> {
    state.db.list_review_logs(study_set_id.as_deref()).map_err(map_err)
}

#[tauri::command]
pub fn acknowledge_review_ui<R: tauri::Runtime>(
    window: tauri::WebviewWindow<R>, state: State<'_, AppState>, expected_command: String, applied_state: serde_json::Value,
) -> CmdResult<bool> {
    if !crate::presentation::trusted_main(&window) { return Ok(false); }
    state.db.acknowledge_review_ui(&expected_command, &applied_state).map_err(map_err)
}

#[tauri::command]
pub fn get_review_stats(
    state: State<'_, AppState>,
    study_set_id: Option<String>,
) -> CmdResult<ReviewStats> {
    let cards = state
        .db
        .list_flashcards(study_set_id.as_deref(), None)
        .map_err(map_err)?;
    let logs = state
        .db
        .list_review_logs(study_set_id.as_deref())
        .map_err(map_err)?;
    Ok(compute_review_stats(&cards, &logs, now_millis()))
}

#[tauri::command]
pub fn search_library(
    state: State<'_, AppState>,
    query: String,
    limit: Option<usize>,
) -> CmdResult<Vec<SearchHit>> {
    state
        .db
        .search_full_text(&query, limit.unwrap_or(40))
        .map_err(map_err)
}

#[tauri::command]
pub fn list_versions(
    state: State<'_, AppState>,
    owner_id: Option<String>,
) -> CmdResult<Vec<NotebookVersionInfo>> {
    core_list_versions(&state.db, owner_id.as_deref()).map_err(map_err)
}

#[tauri::command]
pub fn save_version(
    state: State<'_, AppState>,
    study_set_id: String,
    reason: Option<String>,
    note: String,
) -> CmdResult<NotebookVersionInfo> {
    save_study_version(
        &state.db,
        &study_set_id,
        reason.as_deref().unwrap_or("manual"),
        &note,
    )
    .map_err(map_err)
}

#[tauri::command]
pub fn preview_version(
    state: State<'_, AppState>,
    version_id: String,
) -> CmdResult<VersionPreviewDiff> {
    preview_version_restore(&state.db, &version_id).map_err(map_err)
}

#[tauri::command]
pub fn restore_version(
    state: State<'_, AppState>,
    version_id: String,
) -> CmdResult<NotebookVersionInfo> {
    core_restore_version(&state.db, &version_id).map_err(map_err)
}

#[tauri::command]
pub fn delete_version(state: State<'_, AppState>, version_id: String) -> CmdResult<()> {
    core_delete_version(&state.db, &version_id).map_err(map_err)
}

#[tauri::command]
pub fn get_version_storage(state: State<'_, AppState>) -> CmdResult<VersionStorageStats> {
    version_storage_stats(&state.db).map_err(map_err)
}

#[tauri::command]
pub fn compact_versions(state: State<'_, AppState>) -> CmdResult<VersionStorageStats> {
    core_compact_versions(&state.db).map_err(map_err)
}

#[tauri::command]
pub fn export_backup(
    state: State<'_, AppState>,
    mode: LibraryBackupMode,
    out_path: String,
) -> CmdResult<BackupManifest> {
    let path = PathBuf::from(&out_path);
    let final_path = if path.extension().and_then(|v| v.to_str()).is_some_and(|v| v.eq_ignore_ascii_case("aexusbackup")) {
        path
    } else { path.with_extension("aexusbackup") };
    let manifest = export_library_backup(&state.db, mode, &final_path).map_err(map_err)?;
    aexus_core::backup::record_backup_success(&state.db, &final_path, &manifest.created_at).map_err(map_err)?;
    Ok(manifest)
}

#[tauri::command]
pub fn inspect_backup(bundle_path: String) -> CmdResult<BackupManifest> {
    inspect_library_backup(&PathBuf::from(bundle_path)).map_err(map_err)
}

#[tauri::command]
pub fn restore_backup(bundle_path: String, target_dir: String) -> CmdResult<String> {
    let p = restore_backup_to_directory(&PathBuf::from(bundle_path), &PathBuf::from(target_dir))
        .map_err(map_err)?;
    Ok(p.to_string_lossy().to_string())
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct BackupHistoryItem {
    pub path: String,
    pub manifest: BackupManifest,
}

#[tauri::command]
pub fn list_backups(state: State<'_, AppState>) -> CmdResult<Vec<BackupHistoryItem>> {
    let cfg = load_backup_schedule(&state.db).map_err(map_err)?;
    let items = list_backup_history(&PathBuf::from(&cfg.folder)).map_err(map_err)?;
    Ok(items
        .into_iter()
        .map(|(p, m)| BackupHistoryItem {
            path: p.to_string_lossy().to_string(),
            manifest: m,
        })
        .collect())
}

#[tauri::command]
pub fn get_backup_schedule(state: State<'_, AppState>) -> CmdResult<BackupScheduleConfig> {
    load_backup_schedule(&state.db).map_err(map_err)
}

#[tauri::command]
pub fn save_backup_schedule(
    state: State<'_, AppState>,
    config: BackupScheduleConfig,
) -> CmdResult<BackupScheduleConfig> {
    aexus_core::backup::save_backup_schedule(&state.db, &config).map_err(map_err)?;
    load_backup_schedule(&state.db).map_err(map_err)
}

#[tauri::command]
pub fn export_study_file(
    state: State<'_, AppState>,
    study_set_id: String,
    format: String,
    out_path: String,
    dark_mode: Option<bool>,
) -> CmdResult<String> {
    let out = PathBuf::from(&out_path);
    match format.to_ascii_lowercase().as_str() {
        "md" | "markdown" => export_study_markdown(&state.db, &study_set_id, &out).map_err(map_err)?,
        "opml" => export_study_opml(&state.db, &study_set_id, &out).map_err(map_err)?,
        "svg" => export_study_svg(&state.db, &study_set_id, &out, dark_mode.unwrap_or(false))
            .map_err(map_err)?,
        "xmind" => {
            let (_, wb) = state
                .db
                .get_study_workbook(&study_set_id)
                .map_err(map_err)?
                .ok_or_else(|| "workbook not found".to_string())?;
            write_xmind_file(&wb, &out).map_err(map_err)?;
        }
        "apkg" | "anki" => {
            aexus_core::exporters::export_study_apkg(&state.db,&study_set_id,&out).map_err(map_err)?;
        }
        "opkg" => export_study_opkg(&state.db, &study_set_id, &out).map_err(map_err)?,
        other => return Err(format!("unsupported export format: {other}")),
    }
    Ok(out_path)
}

#[tauri::command]
pub async fn export_document_pdf(state: State<'_, AppState>, document_id: Option<String>,
    study_set_id: Option<String>, output_path: String, options: Option<aexus_core::pdf_engine::PdfExportOptions>)
    -> CmdResult<aexus_core::pdf_engine::PdfExportSummary> {
    let db=std::sync::Arc::clone(&state.db);
    tauri::async_runtime::spawn_blocking(move || aexus_core::pdf_engine::export_document_pdf(
        &db,document_id.as_deref(),study_set_id.as_deref(),std::path::Path::new(&output_path),&options.unwrap_or_default()
    )).await.map_err(map_err)?.map_err(map_err)
}

#[tauri::command]
pub fn export_notebook_file(state: State<'_,AppState>, study_set_id:Option<String>, document_id:Option<String>,
    include_documents:bool, include_history:bool, output_path:String) -> CmdResult<()> {
    aexus_core::exporters::export_notebook_package(&state.db,study_set_id.as_deref(),document_id.as_deref(),
        include_documents,include_history,std::path::Path::new(&output_path)).map_err(map_err)
}

#[tauri::command]
pub fn import_notebook_file(state: State<'_,AppState>, path:String) -> CmdResult<aexus_core::exporters::ImportedNotebookPackage> {
    use aexus_core::exporters::{import_notebook_package,ImportedNotebookPackage};
    let path=PathBuf::from(path);
    let ext=path.extension().and_then(|s|s.to_str()).unwrap_or("").to_ascii_lowercase();
    match ext.as_str() {
        "xmind"=>import_xmind_as_study(&state.db,&path).map(ImportedNotebookPackage::Study),
        "marginnotes"=>import_legacy_marginnotes_sqlite(&state.db,&path).map(ImportedNotebookPackage::Study),
        _=>import_notebook_package(&state.db,&path),
    }.map_err(map_err)
}

#[tauri::command]
pub fn import_package_file(state: State<'_, AppState>, path: String) -> CmdResult<StudySet> {
    let p = PathBuf::from(&path);
    let ext = p
        .extension()
        .and_then(|s| s.to_str())
        .unwrap_or("")
        .to_ascii_lowercase();
    match ext.as_str() {
        "xmind" => import_xmind_as_study(&state.db, &p).map_err(map_err),
        "marginnotes" => import_legacy_marginnotes_sqlite(&state.db, &p).map_err(map_err),
        _ => import_study_package(&state.db, &p).map_err(map_err),
    }
}

#[tauri::command]
pub fn get_setting(state: State<'_, AppState>, key: String) -> CmdResult<Option<String>> {
    PreferenceCatalog::get(&state.db, &key).map_err(map_err)
}

#[tauri::command]
pub fn set_setting<R: tauri::Runtime>(
    app: tauri::AppHandle<R>,
    state: State<'_, AppState>,
    key: String,
    value: String,
) -> CmdResult<String> {
    let validated = PreferenceCatalog::validate(&key, &value).map_err(map_err)?;
    if key == "language" {
        let menu = crate::build_native_menu(&app, &validated).map_err(map_err)?;
        app.set_menu(menu).map_err(map_err)?;
    }
    PreferenceCatalog::set(&state.db, &key, &validated).map_err(map_err)
}

#[tauri::command]
pub fn list_settings(state: State<'_, AppState>) -> CmdResult<HashMap<String, String>> {
    PreferenceCatalog::values(&state.db).map_err(map_err)
}

#[tauri::command]
pub fn read_media_base64(state: State<'_, AppState>, path: String) -> CmdResult<String> {
    let file = std::path::Path::new(&path).canonicalize().map_err(map_err)?;
    let owned = [state.db.managed_documents_dir(), state.db.media_dir()].iter()
        .filter_map(|root| root.canonicalize().ok()).any(|root| file.starts_with(root));
    if !owned {
        // Native imports may still point to an external document or its registered cover.
        let documents = state.db.list_documents(true).map_err(map_err)?;
        let registered = documents.iter().flat_map(|d| std::iter::once(&d.file_path).chain(d.cover_image_path.as_ref()))
            .any(|name| std::path::Path::new(name).canonicalize().is_ok_and(|p| p == file));
        if !registered { return Err("文件不属于当前资料库".into()); }
    }
    let metadata = std::fs::metadata(&file).map_err(map_err)?;
    if !metadata.is_file() || metadata.len() > 48 * 1024 * 1024 {
        return Err("媒体预览超出大小限制，请使用原文播放器".into());
    }
    let bytes = std::fs::read(&file).map_err(map_err)?;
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
    Ok(format!("data:{mime};base64,{}",base64::engine::general_purpose::STANDARD.encode(bytes)))
}

fn parse_hex_rgb(hex: &str) -> Option<[u8; 3]> {
    let clean = hex.trim().trim_start_matches('#');
    if clean.len() != 6 {
        return None;
    }
    let r = u8::from_str_radix(&clean[0..2], 16).ok()?;
    let g = u8::from_str_radix(&clean[2..4], 16).ok()?;
    let b = u8::from_str_radix(&clean[4..6], 16).ok()?;
    Some([r, g, b])
}
