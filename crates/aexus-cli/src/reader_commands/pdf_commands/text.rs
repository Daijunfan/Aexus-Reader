//! Page selectors, cached text retrieval and OCR.
use super::{output, page_source::ReaderPage, render::{render, save_png}, Selection};
use crate::{document, run_offline_ocr, Output};
use aexus_core::{models::ThemePreset, AexusDatabase};
use anyhow::{ensure, Context, Result};
use serde_json::json;
use std::{collections::BTreeSet, path::Path};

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

pub(super) fn recognize(path: &Path, languages: &[String]) -> Result<aexus_core::ocr::OcrResult> {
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
pub(crate) fn ocr_page(reader: &ReaderPage, page: i32, langs: &[String]) -> Result<String> {
    let tile = render(reader, page, 2., ThemePreset::LightWhite, None, false, None)?;
    let tmp = tempfile::tempdir()?;
    let path = tmp.path().join("page.png");
    save_png(&tile.image, &path)?;
    Ok(recognize(&path, langs)?.text)
}
pub(super) fn text_pages(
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
            crate::ai_guard::deny_if_restricted(
                "direct filesystem OCR is blocked under restricted AI policy",
            )?;
            let res = recognize(Path::new(id), &selection_args.languages)?;
            return output(out, json!(res), vec![res.text.clone()], res.text);
        }
        Err(e) => return Err(e),
    };
    let reader = ReaderPage::new(db, doc)?;
    let requested_pages = pages(spec, reader.total)?;
    for &page in &requested_pages {
        crate::ai_guard::check_page(&reader.doc.id, page)?;
    }
    let mut result = Vec::new();
    let mut human = Vec::new();
    let mut ids = Vec::new();
    for page in requested_pages {
        let (old_raw, old_ocr) = db.get_document_page_text(&reader.doc.id, page)?;
        let raw = reader.raw(page, &old_raw)?;
        let ocr = if ocr_only || (live_ocr && old_ocr.is_empty()) {
            ocr_page(&reader, page, &selection_args.languages)?
        } else {
            old_ocr.clone()
        };
        let skip_cache_write = crate::ai_guard::active_policy()
            .is_some_and(|p| !p.capabilities.any_write());
        if !skip_cache_write && (raw != old_raw || ocr != old_ocr) {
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
