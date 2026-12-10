use super::super::types::{require, FoldExportError, FoldExportErrorKind};
use crate::models::{AexusDocument, DocumentFormat, ReaderInkLayerState, StudySet};
use crate::pdf_engine::PdfExportWork;
use anyhow::Result;
use rusqlite::{Connection, OptionalExtension};
use std::collections::HashMap;

fn resolve_id(conn: &Connection, table: &str, requested: &str) -> Result<String> {
    let exact: Option<String> = conn.query_row(
        &format!("SELECT id FROM {table} WHERE id=?1"), [requested], |row| row.get(0),
    ).optional()?;
    if let Some(id) = exact { return Ok(id); }
    if let Ok(uuid) = uuid::Uuid::parse_str(requested) {
        let mut query = conn.prepare(&format!("SELECT id FROM {table}"))?;
        let mut found = None;
        for id in query.query_map([], |row| row.get::<_, String>(0))? {
            let id = id?;
            if uuid::Uuid::parse_str(&id).ok() == Some(uuid) {
                require(found.is_none(), FoldExportErrorKind::Conflict, "Ambiguous UUID identity")?;
                found = Some(id);
            }
        }
        if let Some(id) = found { return Ok(id); }
    }
    Err(FoldExportError::new(FoldExportErrorKind::Unavailable,
        format!("Unavailable {table} ID: {requested}")).into())
}

pub(super) fn document(conn: &Connection, requested: &str) -> Result<AexusDocument> {
    let id = resolve_id(conn, "documents", requested)?;
    let (trashed, file_path, format, raw): (bool, String, String, String) = conn.query_row(
        "SELECT is_trashed,file_path,format,payload_json FROM documents WHERE id=?1", [&id],
        |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?, row.get(3)?)),
    )?;
    let document: AexusDocument = serde_json::from_str(&raw)?;
    require(document.id == id && !trashed && !document.is_trashed,
        FoldExportErrorKind::Unavailable, "PDF source is unavailable")?;
    require(file_path == document.file_path && format == document.format.as_str(),
        FoldExportErrorKind::Conflict, "PDF or folds changed; retry export")?;
    require(document.format == DocumentFormat::Pdf,
        FoldExportErrorKind::InvalidRequest, "Folds require a PDF")?;
    Ok(document)
}

pub(super) fn study(conn: &Connection, requested: &str, document_id: &str) -> Result<StudySet> {
    let id = resolve_id(conn, "study_sets", requested)?;
    let (trashed, raw): (bool, String) = conn.query_row(
        "SELECT is_trashed,payload_json FROM study_sets WHERE id=?1", [&id],
        |row| Ok((row.get(0)?, row.get(1)?)),
    )?;
    let mut study: StudySet = serde_json::from_str(&raw)?;
    require(study.id == id && !trashed && !study.is_trashed,
        FoldExportErrorKind::Unavailable, "Study is unavailable")?;
    let mut mounted = false;
    for source_id in &mut study.document_ids {
        if mounted_id(conn, source_id, document_id)? {
            if source_id != document_id {
                remap_layers(&mut study.ink_layers_by_document, source_id, document_id);
            }
            *source_id = document_id.to_owned();
            mounted = true;
        }
    }
    require(mounted, FoldExportErrorKind::InvalidRequest, "Study does not contain this document")?;
    Ok(study)
}

fn mounted_id(conn: &Connection, stored: &str, canonical: &str) -> Result<bool> {
    if stored == canonical { return Ok(true); }
    let same_uuid = uuid::Uuid::parse_str(stored).ok().zip(uuid::Uuid::parse_str(canonical).ok())
        .is_some_and(|(stored, canonical)| stored == canonical);
    Ok(same_uuid && resolve_id(conn, "documents", stored)? == canonical)
}

fn remap_layers(layers: &mut Option<HashMap<String, ReaderInkLayerState>>, old: &str, new: &str) {
    let Some(layers) = layers else { return; };
    if let Some(state) = layers.remove(old) { layers.entry(new.to_owned()).or_insert(state); }
}

/// Iterative traversal freezes every virtual dependency in the same SQLite read
/// snapshot and rejects cycles before the renderer's recursive materialization.
pub(super) fn dependencies(
    conn: &Connection, root: AexusDocument, work: &PdfExportWork,
) -> Result<Vec<AexusDocument>> {
    let mut documents = Vec::new();
    let mut states = HashMap::<String, bool>::new();
    let mut stack = vec![(root, false)];
    while let Some((mut current, exiting)) = stack.pop() {
        work.check()?;
        if exiting {
            states.insert(current.id, true);
            continue;
        }
        if let Some(finished) = states.get(&current.id) {
            require(*finished, FoldExportErrorKind::Conflict, "Virtual PDF source cycle")?;
            continue;
        }
        states.insert(current.id.clone(), false);
        let mut sources = HashMap::<String, AexusDocument>::new();
        if let Some(layout) = &mut current.virtual_pdf {
            for page in &mut layout.pages {
                work.check()?;
                require(page.page_index >= 0, FoldExportErrorKind::Conflict,
                    "Virtual PDF page index is invalid")?;
                let source = match sources.entry(page.document_id.clone()) {
                    std::collections::hash_map::Entry::Occupied(source) => source.into_mut(),
                    std::collections::hash_map::Entry::Vacant(source) => source.insert(document(conn, &page.document_id)?),
                };
                page.document_id.clone_from(&source.id);
            }
        }
        documents.push(current.clone());
        stack.push((current, true));
        for source in sources.into_values() { stack.push((source, false)); }
    }
    Ok(documents)
}
