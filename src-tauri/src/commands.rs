use crate::AppState;
use aexus_core::backup::{
    export_library_backup, inspect_library_backup, list_backup_history, load_backup_schedule,
    restore_backup_to_directory, save_backup_schedule as core_save_backup_schedule, BackupManifest,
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
use aexus_core::tokens::{highlight_palette, theme_palette};
use aexus_core::versions::{
    compact_versions as core_compact_versions, delete_version as core_delete_version,
    list_versions as core_list_versions, preview_version_restore,
    restore_version as core_restore_version, save_study_version, version_storage_stats,
    VersionPreviewDiff, VersionStorageStats,
};
use aexus_mind::{
    compute_sheet_layout, parse_live_code, serialize_live_code, write_xmind_file, LiveCodeFormat,
    LiveCodeResult, Sheet, SheetLayout, Skeleton, Topic, Workbook, LIVE_CODE_TEMPLATES,
    MIND_MAP_THEMES,
};
use aexus_review::{
    compute_review_stats, export_apkg, ApkgExportOptions, FSRSv5Scheduler, Flashcard,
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
    let settings = db.list_all_kv().map_err(map_err)?;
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
    state.db.upsert_study_set(&study).map_err(map_err)?;
    let mut root = Topic::new(&title);
    root.style.font_size = Some(20.0);
    root.style.fill = Some("#1E304B".to_string());
    root.style.border = Some("#458FF4".to_string());
    root.style.text_color = Some("#FFFFFF".to_string());
    let mut sheet = Sheet::new(&title, root);
    sheet.skeleton = Skeleton::Tree;
    state
        .db
        .save_study_workbook(&study.id, &Workbook::single_sheet(sheet), None)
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
    let preserve_images = state
        .db
        .get_kv("reader.preserve-image-colors")
        .ok()
        .flatten()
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
    state: State<'_, AppState>,
    document_id: String,
    page_index: i32,
    rect: CodableRect,
) -> CmdResult<OcrResult> {
    let doc = state
        .db
        .get_document(&document_id)
        .map_err(map_err)?
        .ok_or_else(|| "document not found".to_string())?;
    let tmp = tempfile::Builder::new()
        .suffix(".png")
        .tempfile()
        .map_err(map_err)?;

    if doc.format == DocumentFormat::Image {
        let img = image::open(&doc.file_path).map_err(map_err)?;
        let (w, h) = (img.width(), img.height());
        let x = ((rect.x.clamp(0.0, 1.0)) * w as f64) as u32;
        let y = ((rect.y.clamp(0.0, 1.0)) * h as f64) as u32;
        let cw = ((rect.width.clamp(0.02, 1.0)) * w as f64).max(16.0) as u32;
        let ch = ((rect.height.clamp(0.02, 1.0)) * h as f64).max(16.0) as u32;
        img.crop_imm(x, y, cw.min(w - x), ch.min(h - y))
            .save(tmp.path())
            .map_err(map_err)?;
    } else {
        let tile = render_pdf_page_png(&PathBuf::from(&doc.file_path), page_index, 2.5, false, None)
            .map_err(map_err)?;
        let bytes = base64::engine::general_purpose::STANDARD
            .decode(&tile.png_base64)
            .map_err(map_err)?;
        let img = image::load_from_memory(&bytes).map_err(map_err)?;
        let (w, h) = (img.width(), img.height());
        let x = ((rect.x.clamp(0.0, 1.0)) * w as f64) as u32;
        let y = ((rect.y.clamp(0.0, 1.0)) * h as f64) as u32;
        let cw = ((rect.width.clamp(0.02, 1.0)) * w as f64).max(16.0) as u32;
        let ch = ((rect.height.clamp(0.02, 1.0)) * h as f64).max(16.0) as u32;
        img.crop_imm(x, y, cw.min(w - x), ch.min(h - y))
            .save(tmp.path())
            .map_err(map_err)?;
    }
    run_offline_ocr(tmp.path()).map_err(map_err)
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
    let mut ex = Excerpt::new(
        &input.study_set_id,
        &input.document_id,
        input.page_index,
        &input.text,
        input.color_index,
    );
    ex.rects = input.rects;
    if let Some(k) = input.kind {
        ex.kind = k;
    }
    ex.media_range = input.media_range;

    let mut linked_topic_id = None;
    if !input.study_set_id.is_empty() && input.auto_add_to_mind_map.unwrap_or(true) {
        if let Some((rev, mut wb)) = state
            .db
            .get_study_workbook(&input.study_set_id)
            .map_err(map_err)?
        {
            let sheet_idx = input
                .sheet_index
                .unwrap_or(0)
                .min(wb.sheets.len().saturating_sub(1));
            if let Some(sheet) = wb.sheets.get_mut(sheet_idx) {
                let sw = &highlight_palette()[(ex.color_index.clamp(0, 15)) as usize];
                let short_title: String = ex.text.chars().take(48).collect();
                let mut topic = Topic::new(short_title);
                topic.notes = ex.text.clone();
                topic.style.fill = Some(sw.card_header.to_string());
                topic.style.border = Some(sw.branch_wire.to_string());
                topic.style.text_color = Some("#101820".to_string());
                topic.set_source_metadata(
                    Some(&ex.id),
                    Some(&ex.document_id),
                    Some(ex.page_index),
                    Some(ex.color_index),
                );
                let tid = topic.id.clone();
                let pid = input
                    .target_parent_topic_id
                    .unwrap_or_else(|| {
                        sheet
                            .root
                            .children
                            .first()
                            .map(|c| c.id.clone())
                            .unwrap_or_else(|| sheet.root.id.clone())
                    });
                if !sheet.add_child(&pid, topic.clone()) {
                    sheet.root.children.push(topic);
                }
                state
                    .db
                    .save_study_workbook(&input.study_set_id, &wb, Some(rev))
                    .map_err(map_err)?;
                ex.linked_node_id = Some(tid.clone());
                linked_topic_id = Some(tid);
            }
        }
    }

    state.db.upsert_excerpt(&ex).map_err(map_err)?;
    Ok(CreateExcerptOutput {
        excerpt: ex,
        linked_topic_id,
    })
}

#[tauri::command]
pub fn update_excerpt(state: State<'_, AppState>, mut excerpt: Excerpt) -> CmdResult<Excerpt> {
    excerpt.updated_at = now_millis();
    state.db.upsert_excerpt(&excerpt).map_err(map_err)?;
    Ok(excerpt)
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
    mut note: PdfExtendedNote,
) -> CmdResult<PdfExtendedNote> {
    note.revision += 1;
    note.updated_at = now_millis();
    state.db.upsert_extended_note(&note).map_err(map_err)?;
    Ok(note)
}

#[tauri::command]
pub fn delete_extended_note(state: State<'_, AppState>, id: String) -> CmdResult<()> {
    state.db.delete_extended_note(&id).map_err(map_err)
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
pub fn get_study_workbook(
    state: State<'_, AppState>,
    study_set_id: String,
) -> CmdResult<WorkbookEnvelope> {
    if let Some((revision, workbook)) = state
        .db
        .get_study_workbook(&study_set_id)
        .map_err(map_err)?
    {
        return Ok(WorkbookEnvelope { revision, workbook });
    }
    let title = state
        .db
        .get_study_set(&study_set_id)
        .map_err(map_err)?
        .map(|s| s.title)
        .unwrap_or_else(|| "中心主题".to_string());
    let wb = Workbook::single_sheet(Sheet::blank_mind_map(&title, &title));
    let rev = state
        .db
        .save_study_workbook(&study_set_id, &wb, None)
        .map_err(map_err)?;
    Ok(WorkbookEnvelope {
        revision: rev,
        workbook: wb,
    })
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
pub fn compute_mindmap_layout(sheet: Sheet, is_dark_host: bool) -> CmdResult<SheetLayout> {
    Ok(compute_sheet_layout(&sheet, is_dark_host))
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
    let algo = state
        .db
        .get_kv("review.algorithm")
        .map_err(map_err)?
        .and_then(|s| ReviewAlgorithm::from_str_opt(&s))
        .unwrap_or(ReviewAlgorithm::Fsrs);
    let retention = state
        .db
        .get_kv("review.desired-retention")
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
pub fn update_flashcard(state: State<'_, AppState>, card: Flashcard) -> CmdResult<Flashcard> {
    state.db.upsert_flashcard(&card).map_err(map_err)?;
    Ok(card)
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
    let manifest = export_library_backup(&state.db, mode, &PathBuf::from(&out_path)).map_err(map_err)?;
    let mut cfg = load_backup_schedule(&state.db).map_err(map_err)?;
    cfg.last_backup_at = Some(manifest.created_at.clone());
    cfg.last_backup_path = Some(out_path);
    let _ = core_save_backup_schedule(&state.db, &cfg);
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
    Ok(config)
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
            let study = state
                .db
                .get_study_set(&study_set_id)
                .map_err(map_err)?
                .ok_or_else(|| "study set not found".to_string())?;
            let cards = state
                .db
                .list_flashcards(Some(&study_set_id), None)
                .map_err(map_err)?;
            export_apkg(
                &cards,
                &out,
                &ApkgExportOptions {
                    deck_name: study.title,
                    ..Default::default()
                },
            )
            .map_err(map_err)?;
        }
        "opkg" => export_study_opkg(&state.db, &study_set_id, &out).map_err(map_err)?,
        other => return Err(format!("unsupported export format: {other}")),
    }
    Ok(out_path)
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
    let val = state.db.get_kv(&key).map_err(map_err)?;
    Ok(val.or_else(|| PreferenceCatalog::default_for(&key).map(|s| s.to_string())))
}

#[tauri::command]
pub fn set_setting(
    state: State<'_, AppState>,
    key: String,
    value: String,
) -> CmdResult<String> {
    let validated = PreferenceCatalog::validate(&key, &value).map_err(map_err)?;
    state.db.set_kv(&key, &validated).map_err(map_err)?;
    Ok(validated)
}

#[tauri::command]
pub fn list_settings(state: State<'_, AppState>) -> CmdResult<HashMap<String, String>> {
    let mut map = HashMap::new();
    for def in PreferenceCatalog::ALL {
        map.insert(def.key.to_string(), def.default_value.to_string());
    }
    for (k, v) in state.db.list_all_kv().map_err(map_err)? {
        map.insert(k, v);
    }
    Ok(map)
}

#[tauri::command]
pub fn read_media_base64(path: String) -> CmdResult<String> {
    let p = PathBuf::from(&path);
    let bytes = std::fs::read(&p).map_err(map_err)?;
    let ext = p
        .extension()
        .and_then(|s| s.to_str())
        .unwrap_or("png")
        .to_ascii_lowercase();
    let mime = match ext.as_str() {
        "jpg" | "jpeg" => "image/jpeg",
        "webp" => "image/webp",
        "gif" => "image/gif",
        "svg" => "image/svg+xml",
        "mp4" | "m4v" => "video/mp4",
        "mov" => "video/quicktime",
        "mp3" => "audio/mpeg",
        "m4a" => "audio/mp4",
        "wav" => "audio/wav",
        _ => "image/png",
    };
    Ok(format!(
        "data:{mime};base64,{}",
        base64::engine::general_purpose::STANDARD.encode(bytes)
    ))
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
