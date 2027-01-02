//! Document raster export and immutable cover replacement.
use super::{
    output, scoped, Doc,
    page_source::{image_page, input_path, ReaderPage, TEXT_PAGE_WIDTH_PT},
    render::{render, save_png, Crop}, text::text_pages,
};
use crate::{document, patch_document, Output};
use aexus_core::{
    exporters::{checked_export_path, write_export, ExportTarget},
    models::ThemePreset, AexusDatabase,
};
use anyhow::{bail, ensure, Context, Result};
use serde_json::json;
use std::fs;

pub(crate) fn doc(db: &AexusDatabase, out: &Output, action: Doc) -> Result<()> {
    match action {
        Doc::PageText { selection, run_ocr } => text_pages(db, out, selection, false, run_ocr),
        Doc::Ocr { selection } => text_pages(db, out, selection, true, true),
        Doc::RenderPage {
            target,
            page,
            scale,
            theme,
            with_annotations,
            studyset,
            region,
            out: dest,
        } => {
            if dest.is_some() {
                crate::ai_guard::deny_if_restricted(
                    "doc render-page --out is blocked under restricted AI policy",
                )?;
            }
            let d = document(db, target.selector()?, false)?;
            crate::ai_guard::check_page(&d.id, page)?;
            let scope = scoped(db, &d, studyset.as_deref())?;
            let theme = ThemePreset::from_str_loose(&theme).context("Unknown reader theme")?;
            let reader = ReaderPage::new(db, d)?;
            let tile = render(
                &reader,
                page,
                scale,
                theme,
                region.rect()?.map(Crop::Native),
                with_annotations,
                scope.as_ref(),
            )?;
            let out_path = checked_export_path(
                db,
                &dest.unwrap_or_else(|| {
                    db.media_dir().join(format!(
                        "render_{}_p{page}_{}_{}x.png",
                        reader.doc.id.chars().take(8).collect::<String>(),
                        theme.as_str(),
                        scale.clamp(0.5, 4.)
                    ))
                }), ExportTarget::ReaderAsset,
            )?;
            let count = save_png(&tile.image, &out_path)?;
            let data = json!({"documentID":reader.doc.id,"documentTitle":reader.doc.title,"pageIndex":page,"pageNumber":page+1,
                "scale":scale.clamp(0.5,4.),"theme":theme,"withAnnotations":with_annotations,"excerptOverlayCount":tile.excerpts,
                "annotationOverlayCount":tile.annotations,"widthPixels":tile.image.width(),"heightPixels":tile.image.height(),"sizeBytes":count,"outputPath":out_path});
            let display_path = if crate::ai_guard::should_redact_paths() {
                aexus_core::ai_policy::REDACTED_PATH_MARKER.to_owned()
            } else {
                out_path.display().to_string()
            };
            output(
                out,
                data,
                vec![display_path.clone()],
                format!(
                    "{} × {} PNG · {}",
                    tile.image.width(),
                    tile.image.height(),
                    display_path
                ),
            )
        }
        Doc::Cover {
            target,
            destination,
            set,
            regenerate,
            out: dest,
            page,
            max_dim,
        } => {
            ensure!(
                max_dim.is_finite() && max_dim > 0.,
                "Maximum cover dimension must be positive"
            );
            let d = document(db, target.selector()?, false)?;
            let old = d
                .cover_image_path
                .as_deref()
                .map(|p| input_path(db, p))
                .filter(|p| p.is_file());
            let dst = dest
                .or(destination)
                .as_deref()
                .map(|p| checked_export_path(db, p, ExportTarget::ReaderAsset))
                .transpose()?;
            let mut action = "inspected";
            let existing = if set.is_some() || regenerate || old.is_none() {
                let image = if let Some(src) = set {
                    action = "replaced";
                    image_page(&src, 0)?.to_rgba8()
                } else {
                    action = if regenerate {
                        "regenerated"
                    } else {
                        "generated"
                    };
                    let reader = ReaderPage::new(db, d.clone())?;
                    render(
                        &reader,
                        page.clamp(0, reader.total - 1),
                        (max_dim / TEXT_PAGE_WIDTH_PT).clamp(1., 3.),
                        ThemePreset::LightWhite,
                        None,
                        false,
                        None,
                    )?
                    .image
                };
                fs::create_dir_all(db.media_dir())?;
                // Publish a new immutable media object so undo and concurrent readers retain their old cover.
                let file = db.media_dir().join(format!(
                    "cover_{}_{}.png",
                    uuid::Uuid::new_v4(),
                    &d.id
                        .chars()
                        .filter(char::is_ascii_alphanumeric)
                        .take(8)
                        .collect::<String>()
                ));
                save_png(&image, &file)?;
                let fresh = db.get_document(&d.id)?.context("Document was removed")?;
                if fresh.cover_image_path != d.cover_image_path || fresh.is_trashed {
                    let _ = fs::remove_file(&file);
                    bail!("Cover changed while rendering; retry");
                }
                if let Err(e) = patch_document(db, &fresh, json!({"coverImagePath":file})) {
                    let _ = fs::remove_file(&file);
                    return Err(e);
                }
                file
            } else {
                old.context("Missing cover")?
            };
            let active = fs::canonicalize(&existing)?;
            let path = if let Some(dst) = dst {
                if dst != active {
                    write_export(&dst, |file| {
                        std::io::copy(&mut fs::File::open(&active)?, file)?;
                        Ok(())
                    })?;
                }
                if action == "inspected" {
                    action = "exported";
                }
                dst
            } else {
                active.clone()
            };
            let (w, h) = image::image_dimensions(&path)?;
            let bytes = fs::metadata(&path)?.len();
            let data = json!({"documentID":d.id,"documentTitle":d.title,"action":action,"coverImagePath":active,"outputPath":path,"widthPixels":w,"heightPixels":h,"sizeBytes":bytes});
            output(
                out,
                data,
                vec![path.display().to_string()],
                format!("Cover {action}: {w} × {h} · {}", path.display()),
            )
        }
    }
}
