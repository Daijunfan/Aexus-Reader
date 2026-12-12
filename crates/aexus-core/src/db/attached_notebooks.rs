use super::*;
use anyhow::ensure;
use serde_json::{json, Value};

// Like Swift's removeUnavailableAttachedNotebooks, unlink a pair as soon as
// either tab is detached. Keep unknown fields on surviving pairs and historical anchors.
pub(crate) fn prune_unmounted_pairs(study: &mut Value) -> bool {
    let Some(pairs) = study.get_mut("attachedNotebooks").and_then(Value::as_array_mut) else {
        return false;
    };
    let mut pairs = std::mem::take(pairs);
    let before = pairs.len();
    let mounted = study["documentIDs"].as_array();
    pairs.retain(|pair| mounted.is_some_and(|ids| {
        ids.contains(&pair["sourceDocumentID"]) && ids.contains(&pair["notebookDocumentID"])
    }));
    let changed = pairs.len() != before;
    study["attachedNotebooks"] = if pairs.is_empty() { Value::Null } else { Value::Array(pairs) };
    changed
}

pub(super) fn repair(conn: &Connection, id: Option<&str>) -> Result<()> {
    const KEY: &str = "migration.attached-notebooks-v1";
    if id.is_none() && read_setting(conn, KEY)?.is_some() { return Ok(()); }
    let sql = if id.is_some() {
        "SELECT id,payload_json FROM study_sets WHERE id=?1"
    } else {
        "SELECT id,payload_json FROM study_sets WHERE ?1 IS NULL AND instr(payload_json,'attachedNotebooks')>0"
    };
    let mut query = conn.prepare(sql)?;
    let rows = query.query_map([id], |r| Ok((r.get::<_,String>(0)?, r.get::<_,String>(1)?)))?;
    for row in rows {
        let (owner, raw) = row?;
        let Ok(mut study) = serde_json::from_str(&raw) else { continue; };
        if prune_unmounted_pairs(&mut study) {
            conn.execute("UPDATE study_sets SET payload_json=?1 WHERE id=?2",
                params![study.to_string(), owner])?;
        }
    }
    if id.is_none() {
        conn.execute("INSERT INTO app_kv VALUES(?1,'1')", [KEY])?;
    }
    Ok(())
}

fn document(conn: &Connection, id: &str) -> Result<AexusDocument> {
    single_payload(conn, "SELECT payload_json FROM documents WHERE id=?1", id)?
        .context("原文或笔记本已不可用")
}

fn same_pair(a: &AttachedPdfNotebook, b: &AttachedPdfNotebook) -> bool {
    a.source_document_id == b.source_document_id
        && a.notebook_document_id == b.notebook_document_id
        && a.page_offset == b.page_offset
}

fn anchor(source: &AexusDocument, pair: &AttachedPdfNotebook, page: i32) -> Value {
    let Some(index) = page.checked_add(pair.page_offset)
        .filter(|index| page >= 0 && *index >= 0 && *index < source.page_count) else {
        return Value::Null;
    };
    let mut value = json!({"sourceDocumentID":source.id, "sourcePageIndex":index});
    if let Some(virtual_page) = source.virtual_pdf.as_ref().and_then(|layout| layout.pages.get(index as usize)) {
        value["virtualPageID"] = json!(virtual_page.id);
    }
    value
}

/// Called after unknown native fields have been merged into an edited annotation.
pub(super) fn update_anchor(conn: &Connection, record: &mut Value) -> Result<()> {
    let (Some(study), Some(notebook), Some(page)) = (
        record["studySetID"].as_str(), record["documentID"].as_str(), record["pageIndex"].as_i64(),
    ) else { return Ok(()); };
    let Some(study) = read_study(conn, study)? else { return Ok(()); };
    let Some(pair) = study.attached_notebooks.as_ref().and_then(|pairs|
        pairs.iter().find(|pair| pair.notebook_document_id == notebook)) else { return Ok(()); };
    let source = document(conn, &pair.source_document_id)?;
    record["attachedNotebookAnchor"] = match i32::try_from(page) {
        Ok(page) if !source.is_trashed => anchor(&source, pair, page),
        _ => Value::Null,
    };
    Ok(())
}

impl AexusDatabase {
    pub fn create_attached_notebook(&self, study_id: &str, source_id: &str) -> Result<StudySet> {
        let source = self.get_document(source_id)?.context("原文已不可用")?;
        ensure!(source.format == DocumentFormat::Pdf && !source.is_trashed && source.page_count > 0,
            "仅可为可用的 PDF 创建附属笔记本");
        let mut notebook = AexusDocument::new(format!("{} · 笔记本", source.title), "",
            DocumentFormat::Pdf, source.page_count, 0);
        let directory = self.managed_documents_dir().join(&notebook.id);
        std::fs::create_dir(&directory)?;
        let result = (|| {
            let path = directory.join("Notebook.pdf");
            crate::pdf_engine::generate_blank_notebook_pdf(&path, "ruled", source.page_count as usize)?;
            notebook.file_path = path.to_string_lossy().into_owned();
            notebook.file_size = i64::try_from(std::fs::metadata(&path)?.len())?;
            notebook.folder_id = source.folder_id.clone();
            let pair = AttachedPdfNotebook { id: String::new(), source_document_id: source.id.clone(),
                notebook_document_id: notebook.id.clone(), page_offset: 0 };
            self.bind_attached_notebook(study_id, &pair, Some(&notebook), Some(&source.file_path))
        })();
        if result.is_err() { let _ = std::fs::remove_dir_all(&directory); }
        result
    }

    pub fn bind_attached_notebook(&self, study_id: &str, pair: &AttachedPdfNotebook,
        new_notebook: Option<&AexusDocument>, expected_source_path: Option<&str>) -> Result<StudySet> {
        self.with_transaction(|conn| {
            let mut study = read_study(conn, study_id)?.context("学习集已不可用")?;
            let source = document(conn, &pair.source_document_id)?;
            ensure!(!study.is_trashed && study.document_ids.contains(&source.id)
                && source.format == DocumentFormat::Pdf && !source.is_trashed && source.page_count > 0
                && source.id != pair.notebook_document_id
                && expected_source_path.is_none_or(|path| source.file_path == path), "原文或学习集已发生变化");
            let existing = study.attached_notebooks.as_deref().unwrap_or_default();
            if new_notebook.is_none() && existing.iter().any(|old| same_pair(old, pair)) {
                let notebook = document(conn, &pair.notebook_document_id)?;
                ensure!(!notebook.is_trashed && notebook.format == DocumentFormat::Pdf
                    && study.document_ids.contains(&notebook.id), "笔记本已不可用");
                return Ok(study);
            }
            ensure!(!existing.iter().any(|old| [&old.source_document_id, &old.notebook_document_id]
                .iter().any(|id| **id == pair.source_document_id || **id == pair.notebook_document_id)),
                "原文或笔记本已有附属关系，请先解除原来的绑定");
            let notebook = if let Some(notebook) = new_notebook {
                let exists: bool = conn.query_row("SELECT EXISTS(SELECT 1 FROM documents WHERE id=?1)",
                    [&notebook.id], |row| row.get(0))?;
                ensure!(!exists && notebook.id == pair.notebook_document_id
                    && notebook.page_count == source.page_count, "笔记本已发生变化");
                study.document_ids.push(notebook.id.clone());
                notebook.clone()
            } else {
                ensure!(study.document_ids.contains(&pair.notebook_document_id), "笔记本未关联到当前学习集");
                document(conn, &pair.notebook_document_id)?
            };
            ensure!(notebook.format == DocumentFormat::Pdf && !notebook.is_trashed && notebook.page_count > 0
                && pair.page_offset > -notebook.page_count && pair.page_offset < source.page_count,
                "原文、笔记本或对应书页已不可用");
            if new_notebook.is_some() { write_document(conn, &notebook)?; }
            for table in ["excerpts", "page_annotations"] {
                let mut query = conn.prepare(&format!(
                    "SELECT id,payload_json FROM {table} WHERE study_set_id=?1 AND document_id=?2"))?;
                let rows = query.query_map(params![study_id, notebook.id], |row|
                    Ok((row.get::<_,String>(0)?, row.get::<_,String>(1)?)))?
                    .collect::<std::result::Result<Vec<_>,_>>()?;
                for (id, raw) in rows {
                    let mut value: Value = serde_json::from_str(&raw)?;
                    let page = value["pageIndex"].as_i64().and_then(|p| i32::try_from(p).ok());
                    value["attachedNotebookAnchor"] = page.map(|page| anchor(&source, pair, page)).unwrap_or(Value::Null);
                    conn.execute(&format!("UPDATE {table} SET payload_json=?1 WHERE id=?2 AND study_set_id=?3"),
                        params![serde_json::to_string(&value)?, id, study_id])?;
                }
            }
            study.attached_notebooks.get_or_insert_with(Vec::new).push(pair.clone());
            study.updated_at = now_millis();
            write_study(conn, &study)?;
            Ok(study)
        })
    }

    pub fn unbind_attached_notebook(&self, study_id: &str, pair: &AttachedPdfNotebook,
        trash_notebook: bool) -> Result<StudySet> {
        self.with_transaction(|conn| {
            let mut study = read_study(conn, study_id)?.context("学习集已不可用")?;
            ensure!(!study.is_trashed && study.attached_notebooks.as_ref()
                .is_some_and(|pairs| pairs.iter().any(|old| same_pair(old, pair))), "附属关系已发生变化");
            if trash_notebook {
                let shared: bool = conn.query_row(
                    "SELECT EXISTS(SELECT 1 FROM study_sets s,json_each(s.payload_json,'$.documentIDs') d
                     WHERE s.id<>?1 AND d.value=?2)",
                    params![study_id, pair.notebook_document_id], |row| row.get(0))?;
                ensure!(!shared, "此笔记本也在其他学习集中，请选择保留笔记本");
                let mut notebook = document(conn, &pair.notebook_document_id)?;
                notebook.is_trashed = true;
                notebook.updated_at = now_millis();
                write_document(conn, &notebook)?;
                study.document_ids.retain(|id| id != &notebook.id);
                if study.active_document_id.as_ref() == Some(&notebook.id) {
                    study.active_document_id = Some(pair.source_document_id.clone());
                }
            }
            if let Some(pairs) = &mut study.attached_notebooks {
                pairs.retain(|old| !same_pair(old, pair));
                if pairs.is_empty() { study.attached_notebooks = None; }
            }
            study.updated_at = now_millis();
            write_study(conn, &study)?;
            Ok(study)
        })
    }
}

#[cfg(test)]
mod tests;
