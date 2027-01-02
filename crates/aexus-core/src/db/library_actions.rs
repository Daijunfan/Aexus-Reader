//! Library actions keep read/modify/write operations under one writer reservation.

use super::{read_study, rows, single_payload, write_study, AexusDatabase};
use crate::models::{now_millis, AexusDocument, CategoryFolder, StudySet};
use aexus_mind::{Sheet, Skeleton, Topic, Workbook};
use anyhow::{bail, Context, Result};
use rusqlite::params;
use std::collections::BTreeSet;

const STUDY_ROOT_FONT_SIZE: f64 = 20.0;
const STUDY_ROOT_FILL: &str = "#1E304B";
const STUDY_ROOT_BORDER: &str = "#458FF4";
const STUDY_ROOT_TEXT: &str = "#FFFFFF";

fn deserialize_double_option<'de, T, D>(deserializer: D) -> std::result::Result<Option<Option<T>>, D::Error>
where
    T: serde::Deserialize<'de>,
    D: serde::Deserializer<'de>,
{
    serde::Deserialize::deserialize(deserializer).map(Some)
}

#[derive(Debug, Clone, Default, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct LibraryEntryPatch {
    /// `None` leaves folder untouched; `Some(None)` moves to root; `Some(Some(id))` moves to folder.
    #[serde(default, alias = "folderID", deserialize_with = "deserialize_double_option")]
    pub folder_id: Option<Option<String>>,
    #[serde(default)]
    pub is_pinned: Option<bool>,
    #[serde(default)]
    pub is_trashed: Option<bool>,
}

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
        let trimmed = name.trim().to_owned();
        anyhow::ensure!(!trimmed.is_empty(), "文件夹名称不能为空");
        self.with_transaction(|conn| {
            let mut folder: CategoryFolder = single_payload(
                conn,
                "SELECT payload_json FROM folders WHERE id=?1",
                id,
            )?
            .context("folder not found")?;
            folder.name = trimmed;
            // Preserve folder metadata unknown to an older client.
            conn.execute(
                "UPDATE folders SET name=?1, payload_json=json_set(payload_json,'$.name',?1) WHERE id=?2",
                params![folder.name, id],
            )?;
            Ok(folder)
        })
    }

    /// Atomically patch folder/pin/trash fields across a batch of library entries in one SQLite
    /// transaction without overwriting concurrent edits (progress, bookmarks, tags, or extensions).
    pub fn patch_library_entries(
        &self,
        kind: &str,
        ids: &[String],
        patch: &LibraryEntryPatch,
    ) -> Result<usize> {
        let table = match kind {
            "document" => "documents",
            "study" => "study_sets",
            _ => bail!("unknown library entry kind: {kind}"),
        };
        if ids.is_empty()
            || (patch.folder_id.is_none()
                && patch.is_pinned.is_none()
                && patch.is_trashed.is_none())
        {
            return Ok(0);
        }
        let target_folder = patch.folder_id.as_ref().map(|opt| {
            opt.as_deref()
                .map(str::trim)
                .filter(|s| !s.is_empty())
                .map(str::to_owned)
        });
        let unique_ids: BTreeSet<&str> = ids
            .iter()
            .map(String::as_str)
            .map(str::trim)
            .filter(|id| !id.is_empty())
            .collect();
        if unique_ids.is_empty() {
            return Ok(0);
        }
        self.with_transaction(|conn| {
            if let Some(Some(ref folder_id)) = target_folder {
                let exists: bool = conn.query_row(
                    "SELECT EXISTS(SELECT 1 FROM folders WHERE id=?1)",
                    [folder_id],
                    |r| r.get(0),
                )?;
                anyhow::ensure!(exists, "找不到目标文件夹");
            }
            let now = now_millis();
            let mut updated = 0usize;
            for id in unique_ids {
                let row: Option<(Option<String>, i64, String)> = conn
                    .query_row(
                        &format!(
                            "SELECT folder_id, is_trashed, payload_json FROM {table} WHERE id=?1"
                        ),
                        [id],
                        |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
                    )
                    .ok();
                let Some((cur_folder, cur_trashed, raw_json)) = row else {
                    continue;
                };
                if cur_trashed != 0 && patch.is_trashed != Some(false) {
                    continue;
                }
                let mut payload: serde_json::Value = serde_json::from_str(&raw_json)?;
                let mut changed = false;
                let mut next_folder = cur_folder.clone();
                let mut next_trashed = cur_trashed;

                if let Some(ref desired_folder) = target_folder {
                    if &cur_folder != desired_folder {
                        next_folder = desired_folder.clone();
                        payload["folderID"] = match desired_folder {
                            Some(fid) => serde_json::Value::String(fid.clone()),
                            None => serde_json::Value::Null,
                        };
                        changed = true;
                    }
                }
                if let Some(desired_pinned) = patch.is_pinned {
                    let cur_pinned = payload["isPinned"].as_bool().unwrap_or(false);
                    if cur_pinned != desired_pinned {
                        payload["isPinned"] = serde_json::Value::Bool(desired_pinned);
                        changed = true;
                    }
                }
                if let Some(desired_trashed) = patch.is_trashed {
                    let desired_flag = if desired_trashed { 1 } else { 0 };
                    if cur_trashed != desired_flag {
                        next_trashed = desired_flag;
                        payload["isTrashed"] = serde_json::Value::Bool(desired_trashed);
                        changed = true;
                    }
                }
                if !changed {
                    continue;
                }
                payload["updatedAt"] = serde_json::json!(now);
                let encoded = serde_json::to_string(&payload)?;
                conn.execute(
                    &format!(
                        "UPDATE {table} SET folder_id=?1, is_trashed=?2, updated_at=?3, payload_json=?4 WHERE id=?5"
                    ),
                    params![next_folder, next_trashed, now, encoded, id],
                )?;
                updated += 1;
            }
            Ok(updated)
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
