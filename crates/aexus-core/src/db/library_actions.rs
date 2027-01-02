//! Library actions keep read/modify/write operations under one writer reservation.

use super::{read_study, rows, single_payload, write_study, AexusDatabase};
use crate::models::{now_millis, AexusDocument, CategoryFolder, StudySet};
use aexus_mind::{Sheet, Skeleton, Topic, Workbook};
use anyhow::{Context, Result};
use rusqlite::params;

const STUDY_ROOT_FONT_SIZE: f64 = 20.0;
const STUDY_ROOT_FILL: &str = "#1E304B";
const STUDY_ROOT_BORDER: &str = "#458FF4";
const STUDY_ROOT_TEXT: &str = "#FFFFFF";

impl AexusDatabase {
    pub fn create_folder(
        &self,
        name: String,
        parent_id: Option<String>,
    ) -> Result<CategoryFolder> {
        let trimmed = name.trim().to_owned();
        anyhow::ensure!(!trimmed.is_empty(), "文件夹名称不能为空");
        let parent_id = parent_id.and_then(|id| {
            let clean = id.trim().to_owned();
            (!clean.is_empty()).then_some(clean)
        });
        self.with_transaction(|conn| {
            if let Some(ref parent) = parent_id {
                let exists: bool = conn.query_row(
                    "SELECT EXISTS(SELECT 1 FROM folders WHERE id=?1)",
                    [parent],
                    |r| r.get(0),
                )?;
                anyhow::ensure!(exists, "找不到上级文件夹");
            }
            let sort_order: i32 = conn.query_row(
                "SELECT coalesce(max(sort_order),-1)+1 FROM folders WHERE parent_id IS ?1",
                [parent_id.as_deref()],
                |r| r.get(0),
            )?;
            let mut folder = CategoryFolder::new(trimmed, parent_id);
            folder.sort_order = sort_order;
            let json = serde_json::to_string(&folder)?;
            conn.execute(
                "INSERT INTO folders (id, parent_id, name, sort_order, payload_json) VALUES (?1, ?2, ?3, ?4, ?5)",
                params![folder.id, folder.parent_id, folder.name, folder.sort_order, json],
            )?;
            Ok(folder)
        })
    }

    pub fn rename_folder(&self, id: &str, name: String) -> Result<CategoryFolder> {
        self.with_transaction(|conn| {
            let mut folder: CategoryFolder = single_payload(
                conn,
                "SELECT payload_json FROM folders WHERE id=?1",
                id,
            )?
            .context("folder not found")?;
            folder.name = name;
            // Preserve folder metadata unknown to an older client.
            conn.execute(
                "UPDATE folders SET name=?1, payload_json=json_set(payload_json,'$.name',?1) WHERE id=?2",
                params![folder.name, id],
            )?;
            Ok(folder)
        })
    }

    pub fn update_document(&self, mut document: AexusDocument) -> Result<AexusDocument> {
        self.with_transaction(|conn| {
            document.updated_at = now_millis();
            rows::write_typed_document(conn, &document)?;
            Ok(document)
        })
    }

    pub fn delete_document(&self, id: &str, permanent: bool) -> Result<()> {
        if permanent {
            return self.delete_document_permanently(id);
        }
        self.with_transaction(|conn| {
            let Some(mut document) = single_payload::<AexusDocument>(
                conn,
                "SELECT payload_json FROM documents WHERE id=?1",
                id,
            )? else {
                return Ok(());
            };
            document.is_trashed = true;
            document.updated_at = now_millis();
            rows::write_typed_document(conn, &document)
        })
    }

    pub fn create_study_set(
        &self,
        title: String,
        document_ids: Vec<String>,
        folder_id: Option<String>,
    ) -> Result<StudySet> {
        let mut study = StudySet::new(title.clone(), document_ids);
        study.folder_id = folder_id;
        let workbook = initial_workbook(&title);
        self.create_study_with_workbook(&study, &workbook)?;
        Ok(study)
    }

    pub fn update_study_set(&self, mut study: StudySet) -> Result<StudySet> {
        self.with_transaction(|conn| {
            study.updated_at = now_millis();
            write_study(conn, &study)?;
            Ok(study)
        })
    }

    pub fn delete_study_set(&self, id: &str, permanent: bool) -> Result<()> {
        if permanent {
            return self.delete_study_set_permanently(id);
        }
        self.with_transaction(|conn| {
            let Some(mut study) = read_study(conn, id)? else {
                return Ok(());
            };
            study.is_trashed = true;
            study.updated_at = now_millis();
            write_study(conn, &study)
        })
    }
}

pub(super) fn initial_workbook(title: &str) -> Workbook {
    let mut root = Topic::new(title);
    root.style.font_size = Some(STUDY_ROOT_FONT_SIZE);
    root.style.fill = Some(STUDY_ROOT_FILL.to_owned());
    root.style.border = Some(STUDY_ROOT_BORDER.to_owned());
    root.style.text_color = Some(STUDY_ROOT_TEXT.to_owned());
    let mut sheet = Sheet::new(title, root);
    sheet.skeleton = Skeleton::Tree;
    Workbook::single_sheet(sheet)
}

#[cfg(test)]
mod tests;
