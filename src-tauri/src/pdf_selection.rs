use crate::AppState;
use aexus_core::models::{CodableRect, DocumentFormat};
use anyhow::{ensure, Context, Result};
use std::path::Path;
#[cfg(target_os = "macos")]
mod worker;

use tauri::State;

#[tauri::command]
pub async fn get_pdf_selection_lines(
    state: State<'_, AppState>,
    document_id: String,
    page_index: i32,
    rects: Vec<CodableRect>,
) -> Result<Vec<Vec<CodableRect>>, String> {
    let db = state.db.clone();
    tauri::async_runtime::spawn_blocking(move || -> Result<Vec<Vec<CodableRect>>> {
        let doc = db.get_document(&document_id)?.context("找不到 PDF 文档")?;
        ensure!(doc.format == DocumentFormat::Pdf, "请选择 PDF 文档");
        ensure!(
            page_index >= 0 && page_index < doc.page_count,
            "页码超出范围"
        );
        ensure!(
            rects.iter().all(
                |r| [r.x, r.y, r.width, r.height, r.x + r.width, r.y + r.height]
                    .iter()
                    .all(|n| n.is_finite())
                    && r.width > 0.
                    && r.height > 0.
            ),
            "文字选区坐标无效"
        );
        if rects.is_empty() {
            return Ok(Vec::new());
        }
        select(Path::new(&doc.file_path), page_index, &rects)
    })
    .await
    .map_err(|e| e.to_string())?
    .map_err(|e| format!("{e:#}"))
}

#[cfg(not(target_os = "macos"))]
fn select(
    path: &Path,
    index: i32,
    rects: &[CodableRect],
) -> Result<Vec<Vec<CodableRect>>> {
    aexus_core::pdf_engine::pdfium_selection_lines(path, index, rects)
}

#[cfg(target_os = "macos")]
fn select(
    path: &Path,
    index: i32,
    rects: &[CodableRect],
) -> Result<Vec<Vec<CodableRect>>> {
    use aexus_core::pdf_engine::{denormalize_native_pdf_rects, normalize_native_pdf_rects};

    let masks = if rects.iter().any(|r| r.is_normalized) {
        denormalize_native_pdf_rects(path, index, rects)?
    } else {
        rects.to_vec()
    };
    let page_index = usize::try_from(index).context("页码超出范围")?;
    let groups = worker::selection(path.to_owned(), page_index, masks)?;
    let flat = groups.iter().flatten().copied().collect::<Vec<_>>();
    let mut screen = normalize_native_pdf_rects(path, index, &flat)?.into_iter();
    Ok(groups
        .into_iter()
        .map(|g| {
            screen
                .by_ref()
                .take(g.len())
                .filter(|r| r.width > 0. && r.height > 0.)
                .collect()
        })
        .collect())
}

#[cfg(target_os = "macos")]
mod mac {
    use super::*;
    use objc2::{
        msg_send,
        rc::{Allocated, Retained},
        runtime::{AnyClass, NSObject},
    };
    use objc2_foundation::{NSPoint, NSRect, NSSize, NSURL};

    const SELECTION_CLIP_MARGIN_PT: f64 = 2.0;
    const MINIMUM_LINE_EXTENT_PT: f64 = 1.0;

    // A direct reference keeps PDFKit linked even when release builds strip unused frameworks.
    #[link(name = "PDFKit", kind = "framework")]
    extern "C" {
        #[link_name = "OBJC_CLASS_$_PDFDocument"]
        static PDF_DOCUMENT_CLASS: AnyClass;
    }

    pub(super) fn selection(
        path: &Path,
        index: usize,
        masks: &[CodableRect],
    ) -> Result<Vec<Vec<CodableRect>>> {
        let url = NSURL::from_file_path(path).context("PDF 文件路径无效")?;
        // PDFDocument owns this PDFPage; all objects stay on the dedicated owner thread.
        let document: Option<Retained<NSObject>> = unsafe {
            let class = &PDF_DOCUMENT_CLASS;
            let allocated: Allocated<NSObject> = msg_send![class, alloc];
            msg_send![allocated, initWithURL: &*url]
        };
        let document = document.context("系统无法打开此 PDF")?;
        let page: Option<Retained<NSObject>> = unsafe { msg_send![&*document, pageAtIndex: index] };
        let page = page.context("系统无法读取 PDF 页")?;
        let mut groups = Vec::with_capacity(masks.len());
        for &mask in masks {
            let area = NSRect::new(
                NSPoint::new(mask.x, mask.y),
                NSSize::new(mask.width, mask.height),
            );
            let selection: Option<Retained<NSObject>> =
                unsafe { msg_send![&*page, selectionForRect: area] };
            let mut group = Vec::new();
            if let Some(selection) = selection {
                let lines: Retained<NSObject> = unsafe { msg_send![&*selection, selectionsByLine] };
                let count: usize = unsafe { msg_send![&*lines, count] };
                if count == 0 {
                    collect(&selection, &page, mask, &mut group);
                } else {
                    for i in 0..count {
                        let line: Retained<NSObject> =
                            unsafe { msg_send![&*lines, objectAtIndex: i] };
                        collect(&line, &page, mask, &mut group);
                    }
                }
            }
            if group.is_empty() {
                group.push(mask);
            }
            groups.push(group);
        }
        Ok(groups)
    }

    fn collect(line: &NSObject, page: &NSObject, mask: CodableRect, group: &mut Vec<CodableRect>) {
        let native: NSRect = unsafe { msg_send![line, boundsForPage: page] };
        let (x, y, w, h) = (
            native.origin.x,
            native.origin.y,
            native.size.width,
            native.size.height,
        );
        if ![x, y, w, h, x + w, y + h].iter().all(|v| v.is_finite()) || w <= 0. || h <= 0. {
            return;
        }
        // ReaderPDFGeometry.tightPerLineRects admits two points around the original selection.
        let left = x.max(mask.x - SELECTION_CLIP_MARGIN_PT);
        let bottom = y.max(mask.y - SELECTION_CLIP_MARGIN_PT);
        let right = (x + w).min(mask.x + mask.width + SELECTION_CLIP_MARGIN_PT);
        let top = (y + h).min(mask.y + mask.height + SELECTION_CLIP_MARGIN_PT);
        if right - left > MINIMUM_LINE_EXTENT_PT && top - bottom > MINIMUM_LINE_EXTENT_PT {
            group.push(CodableRect {
                x: left,
                y: bottom,
                width: right - left,
                height: top - bottom,
                is_normalized: false,
            });
        }
    }
}
