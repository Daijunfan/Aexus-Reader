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
    for (study_id, raw) in studies {
        let mut study: Value = serde_json::from_str(&raw)?;
        if let Some(ids) = study["documentIDs"].as_array_mut() {
            ids.retain(|v| v.as_str() != Some(id));
        }
        if study["activeDocumentID"].as_str() == Some(id) {
            study["activeDocumentID"] = study["documentIDs"].get(0).cloned().unwrap_or(Value::Null);
        }
        if let Some(layers) = study
            .get_mut("inkLayersByDocument")
            .and_then(Value::as_object_mut)
        {
            layers.remove(id);
        }
        conn.execute(
            "UPDATE study_sets SET payload_json=?1 WHERE id=?2",
            params![study.to_string(), study_id],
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
    conn.execute("DELETE FROM study_sets WHERE id=?", [id])?;
    Ok(())
}

pub(super) fn cleanup(db: &AexusDatabase, files: Vec<ManagedFile>) -> Result<()> {
    if files.is_empty() {
        return Ok(());
    }
    let Ok(root) = db.managed_documents_dir().canonicalize() else {
        return Ok(());
    };
    // A second write reservation prevents another process from registering a
    // path between checking surviving references and unlinking a managed copy.
    db.with_transaction(|conn| {
        let mut references = BTreeSet::new();
        let mut q = conn.prepare("SELECT payload_json FROM documents")?;
        for raw in q.query_map([], |r| r.get::<_, String>(0))? {
            let doc: Value = serde_json::from_str(&raw?)?;
            references.extend(doc_files(&doc).filter_map(|path| std::fs::canonicalize(path).ok()));
        }
        drop(q);
        for file in files {
            if uuid::Uuid::parse_str(&file.owner).is_err() {
                continue;
            }
            let dir = root.join(&file.owner);
            let Ok(actual) = file.path.canonicalize() else {
                continue;
            };
            if actual.parent() != Some(dir.as_path()) || references.contains(&actual) {
                continue;
            }
            if file
                .path
                .symlink_metadata()
                .is_ok_and(|m| m.file_type().is_file())
            {
                let _ = std::fs::remove_file(&actual);
                let _ = std::fs::remove_dir(&dir);
            }
        }
        Ok(())
    })
}

impl AexusDatabase {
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
