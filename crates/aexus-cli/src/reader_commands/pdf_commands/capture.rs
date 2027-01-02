//! Excerpt image capture and OCR edits with optimistic source checks.
use super::{
    output, scoped, Capture, ExcerptCmd, OcrArgs, Target,
    page_source::ReaderPage, render::{encode_png, render, Crop}, text::recognize,
};
use crate::{document, nonempty, patch_document, resolve_topic, study_set, Output};
use aexus_core::{
    models::{now_millis, CodableRect, DocumentFormat, Excerpt, ExcerptKind, StudySet, ThemePreset},
    pdf_engine as pdf, AexusDatabase,
};
use anyhow::{ensure, Context, Result};
use image::RgbaImage;
use serde_json::json;
use std::{fs, path::Path};

fn managed_crop(db: &AexusDatabase, image: &RgbaImage) -> Result<tempfile::TempPath> {
    fs::create_dir_all(db.media_dir())?;
    let temp = tempfile::Builder::new()
        .prefix("excerpt_")
        .suffix(".png")
        .tempfile_in(db.media_dir())?;
    encode_png(image, temp.as_file())?;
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
            r.is_none_or(|r| {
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
struct CapturedRegion<'a> {
    page: i32,
    rect: Option<CodableRect>,
    path: &'a Path,
    text: String,
    ocr: Option<String>,
}

fn capture(
    db: &AexusDatabase,
    reader: &ReaderPage,
    scope: Option<&StudySet>,
    args: &Capture,
    offline: bool,
    region: CapturedRegion<'_>,
) -> Result<Excerpt> {
    let CapturedRegion { page, rect, path, text, ocr } = region;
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
    crate::excerpts::capture(
        db, scope, e, add,
        parent.as_ref().map(|p| p.0),
        parent.as_ref().map(|p| p.1.as_str()),
        offline,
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

pub(crate) fn excerpt(db: &AexusDatabase, out: &Output, action: ExcerptCmd, offline: bool) -> Result<()> {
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
            ensure!(
                args.page >= 0 && args.page < reader.total,
                "page {} outside document ({} pages, indexed from zero)",
                args.page,
                reader.total
            );
            let page = args.page;
            crate::ai_guard::check_page(&reader.doc.id, page)?;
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
                offline,
                CapturedRegion {
                    page,
                    rect: tile.rect,
                    path: &path,
                    text: body,
                    ocr: recognized,
                },
            )?;
            let img = path.keep()?;
            let display_img = if crate::ai_guard::should_redact_paths() {
                aexus_core::ai_policy::REDACTED_PATH_MARKER.to_owned()
            } else {
                img.display().to_string()
            };
            output(
                out,
                json!({"excerpt":e,"excerptID":e.id,"nodeID":e.linked_node_id,"documentID":e.document_id,"studySetID":e.study_set_id,
                "pageIndex":page,"imagePath":img}),
                vec![e.id.clone()],
                format!("{} · P. {} · {}", e.id, page + 1, display_img),
            )
        }
        ExcerptCmd::Ocr(a) => excerpt_ocr(db, out, a, false, offline),
        ExcerptCmd::OcrRect(a) => excerpt_ocr(db, out, a, true, offline),
    }
}

fn excerpt_ocr(db: &AexusDatabase, out: &Output, a: OcrArgs, require_rect: bool, offline: bool) -> Result<()> {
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
        crate::ai_guard::check_page(&original.document_id, original.page_index)?;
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
    crate::ai_guard::check_page(&reader.doc.id, page)?;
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
            offline,
            CapturedRegion {
                page,
                rect: tile.rect,
                path: &path,
                text: recognized.text.clone(),
                ocr: Some(recognized.text.clone()),
            },
        )?)
    } else {
        None
    };
    let path = path.keep()?;
    let display_path = if crate::ai_guard::should_redact_paths() {
        aexus_core::ai_policy::REDACTED_PATH_MARKER.to_owned()
    } else {
        path.display().to_string()
    };
    let quiet = saved
        .as_ref()
        .map(|c| c.id.clone())
        .unwrap_or_else(|| recognized.text.clone());
    output(
        out,
        json!({"documentID":reader.doc.id,"pageIndex":page,"rect":raw,"recognizedText":recognized.text,"engine":recognized.engine,
        "imagePath":path,"excerptID":saved.as_ref().map(|s|&s.id),"nodeID":saved.as_ref().and_then(|s|s.linked_node_id.as_ref())}),
        vec![quiet],
        format!("{}\n{}", recognized.text, display_path),
    )
}
