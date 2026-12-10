use super::AexusDatabase;
use crate::models::Excerpt;
use anyhow::{ensure, Result};
use serde::Serialize;
use std::collections::BTreeMap;

#[cfg(test)]
mod tests;

#[derive(Debug, Serialize)]
pub struct StudyExcerptCatalog {
    #[serde(rename = "studySetID")]
    pub study_set_id: String,
    pub excerpts: Vec<Excerpt>,
    /// Only actual memberships. An absent key represents the excerpt itself.
    #[serde(rename = "virtualGroupByExcerptID")]
    pub virtual_group_by_excerpt_id: BTreeMap<String, String>,
}

impl AexusDatabase {
    /// One statement pins both the picker rows and their virtual identities to
    /// the same snapshot, even when another connection publishes a mirror.
    pub fn study_excerpt_catalog(&self, study_set_id: &str) -> Result<StudyExcerptCatalog> {
        ensure!(!study_set_id.trim().is_empty(), "摘录目录需要学习集 ID");
        self.with_conn(|conn| {
            let mut statement = conn.prepare_cached(
                "SELECT e.id, e.payload_json, m.group_id
                 FROM study_sets s
                 LEFT JOIN excerpts e ON e.study_set_id = s.id
                 LEFT JOIN virtual_excerpt_members m
                   ON m.excerpt_id = e.id AND m.study_set_id = s.id
                 WHERE s.id = ?1 AND s.is_trashed = 0
                 ORDER BY e.page_index, e.created_at, e.id",
            )?;
            let mut rows = statement.query([study_set_id])?;
            let mut catalog = StudyExcerptCatalog {
                study_set_id: study_set_id.to_owned(),
                excerpts: Vec::new(),
                virtual_group_by_excerpt_id: BTreeMap::new(),
            };
            let mut found = false;
            while let Some(row) = rows.next()? {
                found = true;
                // An active study with no excerpts has one null-extended row.
                let payload = row.get_ref(1)?;
                if payload == rusqlite::types::ValueRef::Null {
                    continue;
                }
                let excerpt: Excerpt = serde_json::from_str(payload.as_str()?)?;
                ensure!(
                    excerpt.study_set_id == study_set_id && excerpt.id == row.get_ref(0)?.as_str()?,
                    "摘录与学习集索引不一致"
                );
                if let Some(group) = row.get::<_, Option<String>>(2)? {
                    ensure!(!group.trim().is_empty(), "虚拟摘录组 ID 为空");
                    catalog.virtual_group_by_excerpt_id.insert(excerpt.id.clone(), group);
                }
                catalog.excerpts.push(excerpt);
            }
            ensure!(found, "学习集不存在或已移入废纸篓");
            Ok(catalog)
        })
    }
}
