use crate::AppState;
use aexus_core::models::{CodableRect, DocumentFormat};
use anyhow::{ensure, Context, Result};
use std::path::Path;
use tauri::{AppHandle, Runtime, State};

#[tauri::command]
pub async fn get_pdf_selection_lines<R: Runtime>(
    app: AppHandle<R>,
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
        select(app, Path::new(&doc.file_path), page_index, &rects)
    })
    .await
    .map_err(|e| e.to_string())?
    .map_err(|e| format!("{e:#}"))
}

#[cfg(not(target_os = "macos"))]
fn select<R: Runtime>(
    _: AppHandle<R>,
    path: &Path,
    index: i32,
    rects: &[CodableRect],
) -> Result<Vec<Vec<CodableRect>>> {
    aexus_core::pdf_engine::pdfium_selection_lines(path, index, rects)
}

#[cfg(target_os = "macos")]
fn select<R: Runtime>(
    app: AppHandle<R>,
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
    let file = path.to_owned();
    let (tx, rx) = std::sync::mpsc::sync_channel(1);
    app.run_on_main_thread(move || {
        let result = objc2::rc::autoreleasepool(|_| mac::selection(&file, index as usize, &masks));
        let _ = tx.send(result);
    })?;
    let groups = rx.recv().context("系统 PDF 选区读取中断")??;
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
        // PDFDocument owns this PDFPage and every selection stays on its creating main thread.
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
        let left = x.max(mask.x - 2.);
        let bottom = y.max(mask.y - 2.);
        let right = (x + w).min(mask.x + mask.width + 2.);
        let top = (y + h).min(mask.y + mask.height + 2.);
        if right - left > 1. && top - bottom > 1. {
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
