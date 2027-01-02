use super::{excerpt_ops, AexusDatabase};
use anyhow::{ensure, Result};
use rusqlite::{params, Connection, OptionalExtension};
use serde_json::Value;
use std::collections::BTreeSet;
use std::path::PathBuf;

pub(super) struct ManagedFile {
    owner: String,
    path: PathBuf,
}

fn doc_files(row: &Value) -> impl Iterator<Item = &str> {
    [
        row["filePath"].as_str(),
        row["originalFilePath"].as_str(),
        row["coverImagePath"].as_str(),
        row.pointer("/virtualPDF/basePDFPath")
            .and_then(Value::as_str),
    ]
    .into_iter()
    .flatten()
    .filter(|p| !p.is_empty())
}

pub(super) fn delete_document(
    conn: &Connection,
    id: &str,
    deleting: &BTreeSet<String>,
) -> Result<Vec<ManagedFile>> {
    ensure!(!id.is_empty(), "空文档标识");
    let old: Option<String> = conn
        .query_row("SELECT payload_json FROM documents WHERE id=?", [id], |r| {
            r.get(0)
        })
        .optional()?;
    let Some(old) = old else {
        return Ok(Vec::new());
    };
    let old: Value = serde_json::from_str(&old)?;
    super::remember_paper_revisions(conn, conn, None, Some(id))?;
    let mut q=conn.prepare("SELECT d.id,d.title FROM documents d WHERE d.id<>?1 AND EXISTS (SELECT 1 FROM json_each(d.payload_json,'$.virtualPDF.pages') p WHERE json_extract(p.value,'$.documentID')=?1)")?;
    for item in q.query_map([id], |r| {
        Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?))
    })? {
        let (owner, title) = item?;
        ensure!(
            deleting.contains(&owner),
            "「{title}」仍在引用这个 PDF 的书页"
        );
    }
    drop(q);
    let mut q=conn.prepare("SELECT id,payload_json FROM study_sets WHERE json_extract(payload_json,'$.activeDocumentID')=?1 OR EXISTS(SELECT 1 FROM json_each(study_sets.payload_json,'$.documentIDs') WHERE value=?1) OR EXISTS(SELECT 1 FROM json_each(study_sets.payload_json,'$.inkLayersByDocument') WHERE key=?1)")?;
    let studies = q
        .query_map([id], |r| {
            Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?))
        })?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    drop(q);
    let now = crate::models::now_millis();
    for (study_id, raw) in studies {
        let mut study: Value = serde_json::from_str(&raw)?;
        if let Some(ids) = study["documentIDs"].as_array_mut() {
            ids.retain(|v| v.as_str() != Some(id));
        }
        super::prune_unmounted_pairs(&mut study);
        if study["activeDocumentID"].as_str() == Some(id) {
            study["activeDocumentID"] = study["documentIDs"].get(0).cloned().unwrap_or(Value::Null);
        }
        if let Some(layers) = study
            .get_mut("inkLayersByDocument")
            .and_then(Value::as_object_mut)
        {
            layers.remove(id);
        }
        study["updatedAt"] = now.into();
        conn.execute(
            "UPDATE study_sets SET updated_at=?1, payload_json=?2 WHERE id=?3",
            params![now, study.to_string(), study_id],
        )?;
    }
    let mut q = conn.prepare("SELECT id FROM excerpts WHERE document_id=?1")?;
    let excerpts = q
        .query_map([id], |r| r.get::<_, String>(0))?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    drop(q);
    for eid in excerpts {
        excerpt_ops::delete(conn, &eid)?;
    }
    for table in ["flashcards", "mindmap_nodes"] {
        conn.execute(
            &format!("DELETE FROM native_geometry WHERE table_name=?1 AND row_id IN(SELECT id FROM {table} WHERE json_extract(payload_json,'$.documentID')=?2)"),
            params![table, id],
        )?;
        conn.execute(&format!("UPDATE {table} SET payload_json=json_set(payload_json,'$.documentID',NULL,'$.pageIndex',NULL,'$.highlightRect',NULL) WHERE json_extract(payload_json,'$.documentID')=?1"),[id])?;
    }
    conn.execute("UPDATE aexus_fts SET document_id='',page_index=NULL WHERE document_id=?1 AND entity_kind IN ('flashcard','mindMapNode')",[id])?;
    conn.execute("DELETE FROM native_geometry WHERE table_name='page_annotations' AND row_id IN(SELECT id FROM page_annotations WHERE document_id=?)",[id])?;
    for table in [
        "document_pages",
        "excerpts",
        "page_annotations",
        "pdf_extended_notes",
        "virtual_excerpt_members",
    ] {
        conn.execute(&format!("DELETE FROM {table} WHERE document_id=?"), [id])?;
    }
    conn.execute(
        "DELETE FROM virtual_excerpt_pages WHERE source_doc=?1 OR destination_doc=?1",
        [id],
    )?;
    conn.execute("DELETE FROM aexus_fts WHERE document_id=? AND entity_kind IN ('documentPage','ocrText','excerpt')",[id])?;
    conn.execute(
        "DELETE FROM ai_sessions WHERE scope_kind='document' AND scope_id=?1",
        [id],
    )?;
    for key in [
        format!("virtual_toc.v1.{id}"),
        format!("custom_toc.{id}"),
        format!("reader.image.source.{id}"),
        format!("notebook.restore/document/{id}"),
    ] {
        conn.execute("DELETE FROM app_kv WHERE key=?1", [key])?;
    }
    let bookmark_prefix = format!("bookmark_note.{id}.");
    conn.execute(
        "DELETE FROM app_kv WHERE substr(key, 1, length(?1)) = ?1",
        [bookmark_prefix],
    )?;
    conn.execute("DELETE FROM documents WHERE id=?", [id])?;
    Ok(doc_files(&old)
        .map(|path| ManagedFile {
            owner: id.to_owned(),
            path: path.into(),
        })
        .collect())
}

pub(super) fn delete_study(conn: &Connection, id: &str) -> Result<()> {
    ensure!(!id.is_empty(), "空学习集标识属于独立文档");
    super::remember_paper_revisions(conn, conn, Some(id), None)?;
    if let Some(raw) = conn
        .query_row(
            "SELECT value FROM app_kv WHERE key='review.starred.cardIDs'",
            [],
            |r| r.get::<_, String>(0),
        )
        .optional()?
    {
        if let Ok(mut starred) = serde_json::from_str::<Vec<String>>(&raw) {
            let mut q = conn.prepare("SELECT id FROM flashcards WHERE study_set_id=?")?;
            let doomed: BTreeSet<String> = q
                .query_map([id], |r| r.get(0))?
                .collect::<rusqlite::Result<_>>()?;
            drop(q);
            let before = starred.len();
            starred.retain(|card_id| !doomed.contains(card_id));
            if starred.len() != before {
                conn.execute(
                    "UPDATE app_kv SET value=?1 WHERE key='review.starred.cardIDs'",
                    [serde_json::to_string(&starred)?],
                )?;
            }
        }
    }
    conn.execute(
        "DELETE FROM review_undo WHERE card_id IN(SELECT id FROM flashcards WHERE study_set_id=?)",
        [id],
    )?;
    for table in [
        "page_annotations",
        "excerpts",
        "mindmap_nodes",
        "flashcards",
    ] {
        conn.execute(&format!("DELETE FROM native_geometry WHERE table_name=?1 AND row_id IN(SELECT id FROM {table} WHERE study_set_id=?2)"),params![table,id])?;
    }
    for table in [
        "card_link_origins",
        "virtual_excerpt_members",
        "virtual_excerpt_pages",
        "excerpts",
        "page_annotations",
        "pdf_extended_notes",
        "mindmap_nodes",
        "study_mind_maps",
        "mindmap_frames",
        "cross_links",
        "review_logs",
        "flashcards",
        "aexus_fts",
    ] {
        conn.execute(&format!("DELETE FROM {table} WHERE study_set_id=?"), [id])?;
    }
    conn.execute(
        "DELETE FROM ai_sessions WHERE scope_kind='study' AND scope_id=?1",
        [id],
    )?;
    for key in [
        format!("reader.studySet.coverPaletteIndex.{id}"),
        format!("study.map.revision-floor.{id}"),
        format!("notebook.restore/study/{id}"),
        format!("focused_branch_{id}"),
        format!("focused_node_{id}"),
        format!("excerpt_anchor_{id}"),
    ] {
        conn.execute("DELETE FROM app_kv WHERE key=?1", [key])?;
    }
    conn.execute("DELETE FROM study_sets WHERE id=?", [id])?;
    Ok(())
}

fn is_safe_owner_segment(owner: &str) -> bool {
    !owner.is_empty()
        && owner != "."
        && owner != ".."
        && !owner.contains(['/', '\\', ':', '\0'])
        && !owner.chars().any(char::is_control)
}

enum OwnedAssetLocation {
    ManagedDoc {
        owner_dir: PathBuf,
        external_root: Option<PathBuf>,
        restored_lib_dir: Option<PathBuf>,
    },
    Cover {
        owner_dir: Option<PathBuf>,
        external_root: Option<PathBuf>,
        restored_lib_dir: Option<PathBuf>,
    },
}

fn classify_external_under(
    actual: &std::path::Path,
    parent_root: &std::path::Path,
    as_managed_doc: bool,
    restored_lib_dir: Option<PathBuf>,
) -> Option<OwnedAssetLocation> {
    let external_root = parent_root.join("External");
    let rel = actual.strip_prefix(&external_root).ok()?;
    let mut comps = rel.components();
    let Some(std::path::Component::Normal(hash_dir)) = comps.next() else {
        return None;
    };
    let Some(std::path::Component::Normal(_file_name)) = comps.next() else {
        return None;
    };
    if comps.next().is_some() {
        return None;
    }
    let owner_dir = external_root.join(hash_dir);
    if as_managed_doc {
        Some(OwnedAssetLocation::ManagedDoc {
            owner_dir,
            external_root: Some(external_root),
            restored_lib_dir,
        })
    } else {
        Some(OwnedAssetLocation::Cover {
            owner_dir: Some(owner_dir),
            external_root: Some(external_root),
            restored_lib_dir,
        })
    }
}

fn classify_owned_asset(
    actual: &std::path::Path,
    owner: &str,
    managed_root: Option<&std::path::Path>,
    media_root: Option<&std::path::Path>,
) -> Option<OwnedAssetLocation> {
    let cover_name = format!("cover_{owner}.png");
    let is_cover_name = actual
        .file_name()
        .and_then(|n| n.to_str())
        .is_some_and(|name| name == cover_name);

    if let Some(root) = managed_root {
        let owner_dir = root.join(owner);
        if actual.parent() == Some(owner_dir.as_path()) {
            return Some(OwnedAssetLocation::ManagedDoc {
                owner_dir,
                external_root: None,
                restored_lib_dir: None,
            });
        }
        if let Some(ext_loc) = classify_external_under(actual, root, true, None) {
            return Some(ext_loc);
        }
        let restored_root = root.join("RestoredLibraries");
        if let Ok(rel) = actual.strip_prefix(&restored_root) {
            let mut comps = rel.components();
            if let Some(std::path::Component::Normal(lib_name)) = comps.next() {
                let lib_dir = restored_root.join(lib_name);
                let restored_managed = lib_dir.join("ManagedDocuments");
                if let Some(ext_loc) =
                    classify_external_under(actual, &restored_managed, true, Some(lib_dir.clone()))
                {
                    return Some(ext_loc);
                }
                // Merge restores remap document IDs while preserving the restored owner folder name.
                if let Ok(doc_rel) = actual.strip_prefix(&restored_managed) {
                    let mut doc_comps = doc_rel.components();
                    if let (
                        Some(std::path::Component::Normal(restored_owner)),
                        Some(std::path::Component::Normal(_)),
                        None,
                    ) = (doc_comps.next(), doc_comps.next(), doc_comps.next())
                    {
                        if restored_owner != "External" {
                            return Some(OwnedAssetLocation::ManagedDoc {
                                owner_dir: restored_managed.join(restored_owner),
                                external_root: None,
                                restored_lib_dir: Some(lib_dir),
                            });
                        }
                    }
                }
                let restored_media = lib_dir.join("Media");
                if let Some(ext_loc) =
                    classify_external_under(actual, &restored_media, false, Some(lib_dir.clone()))
                {
                    return Some(ext_loc);
                }
                if actual.parent() == Some(restored_media.as_path()) {
                    return Some(OwnedAssetLocation::Cover {
                        owner_dir: None,
                        external_root: None,
                        restored_lib_dir: Some(lib_dir),
                    });
                }
            }
        }
    }
    if let Some(media) = media_root {
        if is_cover_name && actual.parent() == Some(media) {
            return Some(OwnedAssetLocation::Cover {
                owner_dir: None,
                external_root: None,
                restored_lib_dir: None,
            });
        }
        if let Some(ext_loc) = classify_external_under(actual, media, false, None) {
            return Some(ext_loc);
        }
    }
    None
}

fn prune_empty_restored_dirs(lib_dir: &std::path::Path) {
    let _ = std::fs::remove_dir(lib_dir.join("ManagedDocuments").join("External"));
    let _ = std::fs::remove_dir(lib_dir.join("ManagedDocuments"));
    let _ = std::fs::remove_dir(lib_dir.join("Media").join("External"));
    let _ = std::fs::remove_dir(lib_dir.join("Media"));
    let _ = std::fs::remove_dir(lib_dir);
    if let Some(restored_root) = lib_dir.parent() {
        let _ = std::fs::remove_dir(restored_root);
    }
}

pub(super) fn cleanup(db: &AexusDatabase, files: Vec<ManagedFile>) -> Result<()> {
    if files.is_empty() {
        return Ok(());
    }
    let managed_root = crate::portable_path::canonicalize_portable(&db.managed_documents_dir()).ok();
    let media_root = crate::portable_path::canonicalize_portable(&db.media_dir()).ok();
    if managed_root.is_none() && media_root.is_none() {
        return Ok(());
    }
    // A second write reservation prevents another process from registering a
    // path between checking surviving references and unlinking a managed copy.
    db.with_transaction(|conn| {
        let mut references = BTreeSet::new();
        let mut q = conn.prepare("SELECT payload_json FROM documents")?;
        for raw in q.query_map([], |r| r.get::<_, String>(0))? {
            let doc: Value = serde_json::from_str(&raw?)?;
            references.extend(
                doc_files(&doc)
                    .filter_map(|path| crate::portable_path::canonicalize_portable(std::path::Path::new(path)).ok()),
            );
        }
        drop(q);
        // Document snapshots recover deleted owners from their managed source.
        // The external original may be gone by the time a backup is restored.
        let mut history = conn.prepare(
            "SELECT EXISTS(SELECT 1 FROM notebook_versions WHERE owner_kind='document' AND owner_id=?)"
        )?;
        for file in files {
            if !is_safe_owner_segment(&file.owner) {
                continue;
            }
            let Ok(actual) = crate::portable_path::canonicalize_portable(&file.path) else {
                continue;
            };
            if references.contains(&actual)
                || history.query_row([&file.owner], |r| r.get::<_, bool>(0))?
            {
                continue;
            }
            let Some(location) = classify_owned_asset(
                &actual,
                &file.owner,
                managed_root.as_deref(),
                media_root.as_deref(),
            ) else {
                continue;
            };
            let in_managed_doc = matches!(location, OwnedAssetLocation::ManagedDoc { .. });
            if let Ok(meta) = file.path.symlink_metadata() {
                if meta.file_type().is_file() {
                    crate::pdf_engine::evict_document(&actual);
                    let _ = std::fs::remove_file(&actual);
                } else if in_managed_doc && meta.file_type().is_dir() {
                    crate::pdf_engine::clear_documents();
                    let _ = std::fs::remove_dir_all(&actual);
                } else {
                    continue;
                }
                match location {
                    OwnedAssetLocation::ManagedDoc {
                        owner_dir,
                        external_root,
                        restored_lib_dir,
                    } => {
                        let _ = std::fs::remove_dir(&owner_dir);
                        if let Some(ext_root) = external_root {
                            let _ = std::fs::remove_dir(&ext_root);
                        }
                        if let Some(lib_dir) = restored_lib_dir {
                            prune_empty_restored_dirs(&lib_dir);
                        }
                    }
                    OwnedAssetLocation::Cover {
                        owner_dir,
                        external_root,
                        restored_lib_dir,
                    } => {
                        if let Some(dir) = owner_dir {
                            let _ = std::fs::remove_dir(&dir);
                        }
                        if let Some(ext_root) = external_root {
                            let _ = std::fs::remove_dir(&ext_root);
                        }
                        if let Some(lib_dir) = restored_lib_dir {
                            prune_empty_restored_dirs(&lib_dir);
                        }
                    }
                }
            }
        }
        Ok(())
    })
}

#[derive(Debug, Clone, Default, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct EmptyTrashResult {
    pub deleted_document_ids: Vec<String>,
    pub deleted_study_set_ids: Vec<String>,
    pub failed_count: usize,
    pub first_failure: Option<String>,
}

#[derive(Debug, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TrashSelection {
    pub document_ids: BTreeSet<String>,
    pub study_set_ids: BTreeSet<String>,
}

impl AexusDatabase {
    // Patch only the trash flag and timestamp, preserving edits made since the shelf loaded.
    pub fn restore_trash(&self, selection: &TrashSelection) -> Result<usize> {
        self.with_transaction(|conn| {
            let now = crate::models::now_millis();
            let mut count = 0;
            for (table, ids) in [("documents", &selection.document_ids), ("study_sets", &selection.study_set_ids)] {
                if ids.is_empty() { continue; }
                count += conn.execute(
                    &format!("UPDATE {table} SET is_trashed=0, updated_at=?1, \
                        payload_json=json_set(payload_json,'$.isTrashed',json('false'),'$.updatedAt',?1) \
                        WHERE is_trashed=1 AND id IN (SELECT value FROM json_each(?2))"),
                    params![now, serde_json::to_string(ids)?],
                )?;
            }
            Ok(count)
        })
    }

    /// Permanently delete a document only if it is still in the trash inside the write transaction.
    pub fn delete_trashed_document_permanently(&self, id: &str) -> Result<bool> {
        let (deleted, files) = self.with_transaction(|conn| {
            let trashed: Option<i64> = conn
                .query_row("SELECT is_trashed FROM documents WHERE id=?1", [id], |r| r.get(0))
                .optional()?;
            if trashed != Some(1) {
                return Ok((false, Vec::new()));
            }
            let files = delete_document(conn, id, &BTreeSet::new())?;
            Ok((true, files))
        })?;
        cleanup(self, files)?;
        Ok(deleted)
    }

    /// Permanently delete a study set only if it is still in the trash inside the write transaction.
    pub fn delete_trashed_study_set_permanently(&self, id: &str) -> Result<bool> {
        self.with_transaction(|conn| {
            let trashed: Option<i64> = conn
                .query_row("SELECT is_trashed FROM study_sets WHERE id=?1", [id], |r| r.get(0))
                .optional()?;
            if trashed != Some(1) {
                return Ok(false);
            }
            delete_study(conn, id)?;
            Ok(true)
        })
    }

    /// Empty all currently-trashed items inside a single SQLite write transaction, continuing past
    /// individual failures (e.g., documents still referenced by an active virtual PDF) just like Swift
    /// `AexusDatabase.deleteTrashedDocumentPermanently` + `LibraryStoreExtensions.libraryEmptyTrash`.
    pub fn empty_trash_partial(&self) -> Result<EmptyTrashResult> {
        self.purge_trash(None)
    }

    /// Limit desktop confirmations to their original owners, even after a concurrent trash operation.
    pub fn purge_trash(&self, selection: Option<&TrashSelection>) -> Result<EmptyTrashResult> {
        let (result, files) = self.with_transaction(|conn| {
            let studies: Vec<String> = {
                let mut q = conn.prepare(
                    "SELECT id FROM study_sets WHERE is_trashed=1 ORDER BY updated_at DESC,id",
                )?;
                let rows = q
                    .query_map([], |r| r.get(0))?
                    .collect::<rusqlite::Result<Vec<String>>>()?;
                rows
            };
            // Delete trashed virtual PDFs before source PDFs so a trashed pair purges cleanly.
            let docs: Vec<String> = {
                let mut q = conn.prepare(
                    "SELECT id FROM documents WHERE is_trashed=1 \
                     ORDER BY CASE WHEN json_extract(payload_json,'$.virtualPDF') IS NOT NULL THEN 0 ELSE 1 END, \
                     updated_at DESC, id",
                )?;
                let rows = q
                    .query_map([], |r| r.get(0))?
                    .collect::<rusqlite::Result<Vec<String>>>()?;
                rows
            };
            let mut result = EmptyTrashResult::default();
            let mut files = Vec::new();
            let empty_set = BTreeSet::new();

            // Iterate fixed-point so arbitrarily deep chains of trashed virtual PDFs
            // (virtual C -> virtual B -> source A) purge cleanly on the first attempt.
            let mut remaining: Vec<String> = docs
                .into_iter()
                .filter(|id| selection.is_none_or(|s| s.document_ids.contains(id)))
                .collect();
            while !remaining.is_empty() {
                let mut next_remaining = Vec::new();
                let mut progressed = false;
                let mut round_first_failure: Option<String> = None;
                for id in remaining {
                    conn.execute_batch("SAVEPOINT empty_trash_item")?;
                    match delete_document(conn, &id, &empty_set) {
                        Ok(item_files) => {
                            conn.execute_batch("RELEASE SAVEPOINT empty_trash_item")?;
                            progressed = true;
                            result.deleted_document_ids.push(id);
                            files.extend(item_files);
                        }
                        Err(err) => {
                            conn.execute_batch(
                                "ROLLBACK TO SAVEPOINT empty_trash_item; RELEASE SAVEPOINT empty_trash_item",
                            )?;
                            if round_first_failure.is_none() {
                                round_first_failure = Some(err.to_string());
                            }
                            next_remaining.push(id);
                        }
                    }
                }
                if !progressed {
                    result.failed_count += next_remaining.len();
                    if result.first_failure.is_none() {
                        result.first_failure = round_first_failure;
                    }
                    break;
                }
                remaining = next_remaining;
            }
            for id in studies {
                if selection.is_some_and(|s| !s.study_set_ids.contains(&id)) { continue; }
                conn.execute_batch("SAVEPOINT empty_trash_item")?;
                match delete_study(conn, &id) {
                    Ok(()) => {
                        conn.execute_batch("RELEASE SAVEPOINT empty_trash_item")?;
                        result.deleted_study_set_ids.push(id);
                    }
                    Err(err) => {
                        conn.execute_batch(
                            "ROLLBACK TO SAVEPOINT empty_trash_item; RELEASE SAVEPOINT empty_trash_item",
                        )?;
                        result.failed_count += 1;
                        if result.first_failure.is_none() {
                            result.first_failure = Some(err.to_string());
                        }
                    }
                }
            }
            Ok((result, files))
        })?;
        cleanup(self, files)?;
        Ok(result)
    }

    /// Return the documents and study sets actually purged from this database.
    pub fn empty_trash(&self) -> Result<(Vec<String>, Vec<String>)> {
        let (docs, studies, files) = self.with_transaction(|conn| {
            let ids = |table: &str| -> Result<Vec<String>> {
                let mut q = conn.prepare(&format!(
                    "SELECT id FROM {table} WHERE is_trashed=1 ORDER BY updated_at DESC,id"
                ))?;
                let rows = q
                    .query_map([], |r| r.get(0))?
                    .collect::<rusqlite::Result<Vec<String>>>()?;
                Ok(rows)
            };
            let studies = ids("study_sets")?;
            let docs = ids("documents")?;
            let deleting = docs.iter().cloned().collect();
            for id in &studies {
                delete_study(conn, id)?;
            }
            let mut files = Vec::new();
            for id in &docs {
                files.extend(delete_document(conn, id, &deleting)?);
            }
            Ok((docs, studies, files))
        })?;
        cleanup(self, files)?;
        Ok((docs, studies))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::models::{AexusDocument, DocumentFormat, VirtualPdfLayout, VirtualPdfPage};

    #[test]
    fn confirmed_trash_targets_exclude_later_additions_and_restored_items() -> Result<()> {
        let db = AexusDatabase::open_in_memory()?;
        let mut doc = AexusDocument::new("Draft", "/tmp/draft.pdf", DocumentFormat::Pdf, 2, 0);
        doc.is_trashed = true;
        db.upsert_document(&doc)?;
        let selection = TrashSelection {
            document_ids: BTreeSet::from([doc.id.clone()]),
            study_set_ids: BTreeSet::new(),
        };
        let study = db.create_study_set("Later".into(), Vec::new(), None)?;
        db.delete_study_set(&study.id, false)?;
        doc.bookmarks.push(1);
        db.upsert_document(&doc)?;
        assert_eq!(db.restore_trash(&selection)?, 1);
        assert_eq!(db.restore_trash(&selection)?, 0);
        let result = db.purge_trash(Some(&selection))?;
        assert!(result.deleted_document_ids.is_empty() && result.deleted_study_set_ids.is_empty());
        let restored = db.get_document(&doc.id)?.unwrap();
        assert!(!restored.is_trashed);
        assert_eq!(restored.bookmarks, vec![1]);
        assert_eq!(db.empty_trash_partial()?.deleted_study_set_ids, vec![study.id]);
        Ok(())
    }

    #[test]
    fn empty_trash_partial_skips_restored_items_and_continues_past_virtual_pdf_refs() -> Result<()> {
        let db = AexusDatabase::open_in_memory()?;
        let mut source = AexusDocument::new("Source", "/tmp/source.pdf", DocumentFormat::Pdf, 2, 0);
        source.is_trashed = true;
        db.upsert_document(&source)?;

        let mut other = AexusDocument::new("Other", "/tmp/other.pdf", DocumentFormat::Pdf, 1, 0);
        other.is_trashed = true;
        db.upsert_document(&other)?;

        let mut live_virtual =
            AexusDocument::new("Active Virtual", "/tmp/virtual.pdf", DocumentFormat::Pdf, 1, 0);
        live_virtual.virtual_pdf = Some(VirtualPdfLayout {
            pages: vec![VirtualPdfPage {
                id: "vp-1".into(),
                document_id: source.id.clone(),
                page_index: 0,
                source_excerpt_ids: Vec::new(),
            }],
        });
        db.upsert_document(&live_virtual)?;

        let mut restored = AexusDocument::new("Restored", "/tmp/restored.pdf", DocumentFormat::Pdf, 1, 0);
        restored.is_trashed = false;
        db.upsert_document(&restored)?;

        let study = db.create_study_set("Trashed Study".into(), Vec::new(), None)?;
        db.delete_study_set(&study.id, false)?;

        // Restored item must not be purged by delete_trashed_document_permanently.
        assert!(!db.delete_trashed_document_permanently(&restored.id)?);
        assert!(db.get_document(&restored.id)?.is_some());

        // Partial empty trash must delete `other` and `study` even though `source` is blocked by `live_virtual`.
        let res = db.empty_trash_partial()?;
        assert_eq!(res.deleted_document_ids, vec![other.id.clone()]);
        assert_eq!(res.deleted_study_set_ids, vec![study.id.clone()]);
        assert_eq!(res.failed_count, 1);
        assert!(res.first_failure.as_deref().unwrap_or("").contains("仍在引用"));
        assert!(db.get_document(&source.id)?.is_some());
        assert!(db.get_document(&other.id)?.is_none());
        assert!(db.get_document(&restored.id)?.is_some());
        assert!(db.get_study_set(&study.id)?.is_none());

        // When both virtual PDF and its source PDF are trashed, both purge cleanly.
        db.delete_document(&live_virtual.id, false)?;
        let res2 = db.empty_trash_partial()?;
        assert_eq!(res2.failed_count, 0);
        assert_eq!(res2.deleted_document_ids.len(), 2);
        assert!(db.get_document(&source.id)?.is_none());
        assert!(db.get_document(&live_virtual.id)?.is_none());
        Ok(())
    }

    #[test]
    fn purge_trash_handles_chained_virtual_pdfs_in_single_pass() -> Result<()> {
        let db = AexusDatabase::open_in_memory()?;
        let mut source = AexusDocument::new("Source", "/tmp/s.pdf", DocumentFormat::Pdf, 2, 0);
        source.is_trashed = true;
        db.upsert_document(&source)?;

        let mut mid = AexusDocument::new("Mid Virtual", "/tmp/m.pdf", DocumentFormat::Pdf, 1, 0);
        mid.is_trashed = true;
        mid.updated_at = 100.0;
        mid.virtual_pdf = Some(VirtualPdfLayout {
            pages: vec![VirtualPdfPage {
                id: "p1".into(),
                document_id: source.id.clone(),
                page_index: 0,
                source_excerpt_ids: Vec::new(),
            }],
        });
        db.upsert_document(&mid)?;

        // Older updated_at ensures `mid` is tried BEFORE `top` in the initial sort order.
        let mut top = AexusDocument::new("Top Virtual", "/tmp/t.pdf", DocumentFormat::Pdf, 1, 0);
        top.is_trashed = true;
        top.updated_at = 50.0;
        top.virtual_pdf = Some(VirtualPdfLayout {
            pages: vec![VirtualPdfPage {
                id: "p2".into(),
                document_id: mid.id.clone(),
                page_index: 0,
                source_excerpt_ids: Vec::new(),
            }],
        });
        db.upsert_document(&top)?;

        let res = db.empty_trash_partial()?;
        assert_eq!(res.failed_count, 0);
        assert_eq!(res.deleted_document_ids.len(), 3);
        assert!(db.get_document(&source.id)?.is_none());
        assert!(db.get_document(&mid.id)?.is_none());
        assert!(db.get_document(&top.id)?.is_none());
        Ok(())
    }

    #[test]
    fn permanent_delete_cleans_ai_sessions_kv_native_geometry_and_restored_files() -> Result<()> {
        use crate::db::ai_sessions::CreateAiSessionInput;
        let tmp = tempfile::tempdir()?;
        let db = AexusDatabase::open(tmp.path().join("reader.sqlite"))?;

        let owner_id = uuid::Uuid::new_v4().to_string().to_uppercase();
        let restored_lib = db
            .managed_documents_dir()
            .join("RestoredLibraries")
            .join("Library-test");
        let doc_dir = restored_lib.join("ManagedDocuments").join(&owner_id);
        let media_dir = restored_lib.join("Media");
        std::fs::create_dir_all(&doc_dir)?;
        std::fs::create_dir_all(&media_dir)?;
        let doc_file = doc_dir.join("book.pdf");
        let cover_file = media_dir.join(format!("cover_{owner_id}.png"));
        std::fs::write(&doc_file, b"%PDF-1.4")?;
        std::fs::write(&cover_file, b"png")?;

        let mut doc = AexusDocument::new(
            "Restored Book",
            doc_file.to_string_lossy(),
            DocumentFormat::Pdf,
            2,
            8,
        );
        doc.id = owner_id.clone();
        doc.cover_image_path = Some(cover_file.to_string_lossy().into_owned());
        db.upsert_document(&doc)?;

        let mut study = db.create_study_set("Study".into(), vec![doc.id.clone()], None)?;
        study.updated_at = 1.0;
        db.upsert_study_set(&study)?;

        let doc_ai = db.create_ai_session(
            CreateAiSessionInput {
                scope_kind: Some("document".into()),
                scope_id: Some(doc.id.clone()),
                ..Default::default()
            },
            "claude",
        )?;
        let study_ai = db.create_ai_session(
            CreateAiSessionInput {
                scope_kind: Some("study".into()),
                scope_id: Some(study.id.clone()),
                ..Default::default()
            },
            "claude",
        )?;
        db.set_kv(&format!("bookmark_note.{}.0", doc.id), "note")?;
        db.set_kv(&format!("custom_toc.{}", doc.id), "[]")?;
        db.set_kv(&format!("focused_node_{}", study.id), "n1")?;
        db.set_kv(&format!("excerpt_anchor_{}", study.id), "n2")?;

        db.delete_document_permanently(&doc.id)?;
        assert!(!doc_file.exists(), "restored managed doc must be reclaimed");
        assert!(!cover_file.exists(), "restored cover must be reclaimed");
        assert!(!restored_lib.exists(), "empty restored library dir must be pruned");
        assert!(db.get_ai_session(&doc_ai.id)?.is_none());
        assert!(db.get_kv(&format!("bookmark_note.{}.0", doc.id))?.is_none());
        assert!(db.get_kv(&format!("custom_toc.{}", doc.id))?.is_none());
        let updated_study = db.get_study_set(&study.id)?.unwrap();
        assert!(updated_study.updated_at > 1.0, "study updated_at must bump");
        assert!(updated_study.document_ids.is_empty());

        db.delete_study_set_permanently(&study.id)?;
        assert!(db.get_ai_session(&study_ai.id)?.is_none());
        assert!(db.get_kv(&format!("focused_node_{}", study.id))?.is_none());
        assert!(db.get_kv(&format!("excerpt_anchor_{}", study.id))?.is_none());
        Ok(())
    }

    #[test]
    fn permanent_delete_reclaims_merge_remapped_and_external_assets_and_cleans_starred_cards() -> Result<()> {
        let tmp = tempfile::tempdir()?;
        let db = AexusDatabase::open(tmp.path().join("reader.sqlite"))?;

        // Merge restore keeps the original folder/cover name while assigning a remapped document ID.
        let original_id = "OLD-OWNER-ID";
        let remapped_id = "NEW-REMAPPED-ID";
        let restored_lib = db
            .managed_documents_dir()
            .join("RestoredLibraries")
            .join("Library-merged");
        let merge_doc_dir = restored_lib.join("ManagedDocuments").join(original_id);
        let merge_media_dir = restored_lib.join("Media");
        let merge_ext_doc_dir = restored_lib
            .join("ManagedDocuments")
            .join("External")
            .join("0123456789abcdef");
        let direct_ext_dir = db.managed_documents_dir().join("External").join("fedcba9876543210");
        std::fs::create_dir_all(&merge_doc_dir)?;
        std::fs::create_dir_all(&merge_media_dir)?;
        std::fs::create_dir_all(&merge_ext_doc_dir)?;
        std::fs::create_dir_all(&direct_ext_dir)?;

        let merge_doc_file = merge_doc_dir.join("merged.pdf");
        let merge_cover_file = merge_media_dir.join(format!("cover_{original_id}.png"));
        let merge_ext_file = merge_ext_doc_dir.join("ext.pdf");
        let shared_ext_file = direct_ext_dir.join("shared.pdf");
        std::fs::write(&merge_doc_file, b"%PDF-1.4")?;
        std::fs::write(&merge_cover_file, b"png")?;
        std::fs::write(&merge_ext_file, b"%PDF-1.4")?;
        std::fs::write(&shared_ext_file, b"%PDF-1.4")?;

        let mut merged_doc = AexusDocument::new(
            "Merged Book",
            merge_doc_file.to_string_lossy(),
            DocumentFormat::Pdf,
            1,
            8,
        );
        merged_doc.id = remapped_id.into();
        merged_doc.cover_image_path = Some(merge_cover_file.to_string_lossy().into_owned());
        db.upsert_document(&merged_doc)?;

        let mut ext_doc = AexusDocument::new(
            "Ext Book",
            merge_ext_file.to_string_lossy(),
            DocumentFormat::Pdf,
            1,
            8,
        );
        ext_doc.id = "EXT-DOC-1".into();
        db.upsert_document(&ext_doc)?;

        let mut shared_a = AexusDocument::new(
            "Shared A",
            shared_ext_file.to_string_lossy(),
            DocumentFormat::Pdf,
            1,
            8,
        );
        shared_a.id = "SHARED-A".into();
        let mut shared_b = AexusDocument::new(
            "Shared B",
            shared_ext_file.to_string_lossy(),
            DocumentFormat::Pdf,
            1,
            8,
        );
        shared_b.id = "SHARED-B".into();
        db.upsert_document(&shared_a)?;
        db.upsert_document(&shared_b)?;

        db.delete_document_permanently(&merged_doc.id)?;
        assert!(!merge_doc_file.exists(), "merge-remapped doc must be reclaimed");
        assert!(!merge_cover_file.exists(), "merge-remapped cover must be reclaimed");

        db.delete_document_permanently(&ext_doc.id)?;
        assert!(!merge_ext_file.exists(), "restored External/ doc must be reclaimed");
        assert!(!restored_lib.exists(), "empty restored lib dir must be pruned");

        db.delete_document_permanently(&shared_a.id)?;
        assert!(shared_ext_file.exists(), "shared External/ file must survive while another doc references it");
        db.delete_document_permanently(&shared_b.id)?;
        assert!(!shared_ext_file.exists(), "External/ file must be reclaimed once last reference is deleted");

        // Deleting a study permanently must prune its card IDs from review.starred.cardIDs.
        let study_a = db.create_study_set("Study A".into(), Vec::new(), None)?;
        let study_b = db.create_study_set("Study B".into(), Vec::new(), None)?;
        let mut card_a = aexus_review::Flashcard::new(&study_a.id, "Deck A", "Title A", "Q1", "A1");
        card_a.id = "card-a".into();
        let mut card_b = aexus_review::Flashcard::new(&study_b.id, "Deck B", "Title B", "Q2", "A2");
        card_b.id = "card-b".into();
        db.upsert_flashcard(&card_a)?;
        db.upsert_flashcard(&card_b)?;
        db.set_kv("review.starred.cardIDs", r#"["card-a","card-b"]"#)?;

        db.delete_study_set_permanently(&study_a.id)?;
        let starred: Vec<String> = serde_json::from_str(
            &db.get_kv("review.starred.cardIDs")?.unwrap_or_default(),
        )?;
        assert_eq!(starred, vec!["card-b"]);
        Ok(())
    }
}
