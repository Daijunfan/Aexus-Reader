use super::files::{self, SourceFiles};
use super::plan::{Page, MIN_BAND_POINTS};
use super::snapshot::Snapshot;
use crate::db::AexusDatabase;
use crate::pdf_engine::{PdfExportWork, PdfPageGeometry};
use anyhow::{Context, Result};
use rusqlite::params;
use serde_json::Value;
use std::collections::HashMap;

mod assets;

fn note_y(geometry: &PdfPageGeometry, raw: &Value) -> f64 {
    let point = &raw["anchor"];
    if let Some((x, y)) = point["x"].as_f64().zip(point["y"].as_f64()) {
        let (media, crop, rotation) = geometry.page_boxes();
        let px = media[0] + x * (media[2] - media[0]);
        let py = media[1] + y * (media[3] - media[1]);
        return (match rotation {
            90 => px - crop[0],
            180 => py - crop[1],
            270 => crop[2] - px,
            _ => crop[3] - py,
        }).clamp(0., geometry.h);
    }
    raw["anchorY"].as_f64().unwrap_or(0.).clamp(0., 1.) * geometry.h
}

pub(super) fn retain(
    snapshot: &Snapshot, stage: &AexusDatabase, pages: &[Page],
    notes: Vec<Value>, sources: &mut SourceFiles, work: &PdfExportWork,
) -> Result<usize> {
    let storage_root = &snapshot.storage_root;
    let document = &snapshot.document.id;
    let study = snapshot.study.as_ref().map(|study| study.id.as_str());
    let index = pages.iter().enumerate().map(|(index, page)| (page.orig, (index, page)))
        .collect::<HashMap<_, _>>();
    let mut count = 0;
    let mut assets = HashMap::<String, String>::new();
    for mut note in notes {
        work.check()?;
        let Some((index, page)) = note["pageIndex"].as_i64()
            .and_then(|number| i32::try_from(number).ok()).and_then(|number| index.get(&number))
        else { continue; };
        let y = note_y(&page.geometry, &note);
        let mut prefix = 0.;
        let mut anchor = None;
        for &(start, end) in &page.bands {
            work.check()?;
            if y >= start - MIN_BAND_POINTS && y <= end + MIN_BAND_POINTS {
                anchor = Some((prefix + (y - start).clamp(0., end - start)) / page.height);
                break;
            }
            prefix += end - start;
        }
        let Some(anchor) = anchor else { continue; };
        if let Some(object) = note.as_object_mut() { object.remove("anchor"); }
        note["anchorY"] = anchor.into();
        note["pageIndex"] = (*index).into();
        for block in note.get_mut("blocks").and_then(Value::as_array_mut).into_iter().flatten() {
            work.check()?;
            if let Some(raw) = block["imagePath"].as_str().map(str::to_owned) {
                let path = match assets.get(&raw) {
                    Some(path) => path.clone(),
                    None => {
                        let path = assets::copy_image(storage_root, stage, &raw, sources, work)?;
                        assets.insert(raw, path.clone());
                        path
                    }
                };
                block["imagePath"] = path.into();
            }
        }
        let id = note["id"].as_str().context("Unidentified paper note")?;
        let revision = note["revision"].as_i64().unwrap_or(0);
        stage.with_conn(|conn| {
            conn.execute("INSERT INTO pdf_extended_notes(id,document_id,study_set_id,page_index,revision,payload_json) VALUES(?1,?2,?3,?4,?5,?6)",
                params![id, document, study.unwrap_or(""), i64::try_from(*index)?, revision, note.to_string()])?;
            Ok(())
        })?;
        count += 1;
    }
    sources.verify(work)?;
    Ok(count)
}

#[cfg(test)]
mod tests;
