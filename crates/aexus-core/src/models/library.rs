//! Library folders, search results, statistics, and version listings.

use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use uuid::Uuid;

use super::now_millis;

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CategoryFolder {
    pub id: String,
    pub name: String,
    #[serde(rename = "parentID", default)]
    pub parent_id: Option<String>,
    #[serde(default = "default_folder_icon")]
    pub icon_name: String,
    #[serde(default)]
    pub sort_order: i32,
    pub created_at: f64,
}

fn default_folder_icon() -> String {
    "folder".to_string()
}

impl CategoryFolder {
    pub fn new(name: impl Into<String>, parent_id: Option<String>) -> Self {
        Self {
            id: Uuid::new_v4().to_string().to_uppercase(),
            name: name.into(),
            parent_id,
            icon_name: default_folder_icon(),
            sort_order: 0,
            created_at: now_millis(),
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum SearchHitKind {
    DocumentPage,
    OcrText,
    Excerpt,
    MindMapNode,
    Comment,
    Flashcard,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SearchHit {
    pub id: String,
    pub kind: SearchHitKind,
    #[serde(rename = "entityID")]
    pub entity_id: String,
    #[serde(rename = "studySetID", default)]
    pub study_set_id: Option<String>,
    #[serde(rename = "documentID", default)]
    pub document_id: Option<String>,
    #[serde(default)]
    pub page_index: Option<i32>,
    pub title: String,
    pub snippet: String,
    #[serde(default)]
    pub tags: Vec<String>,
    pub score: f64,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct LibraryStats {
    pub document_count: usize,
    pub trashed_document_count: usize,
    pub study_set_count: usize,
    pub folder_count: usize,
    pub excerpt_count: usize,
    pub annotation_count: usize,
    pub extended_note_count: usize,
    pub flashcard_count: usize,
    pub due_flashcard_count: usize,
    pub version_count: usize,
    pub tag_counts: HashMap<String, usize>,
    #[serde(default)]
    pub document_card_counts: HashMap<String, usize>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct NotebookVersionInfo {
    pub id: String,
    pub owner_kind: String, // "study" | "document"
    pub owner_id: String,
    pub owner_title: String,
    pub reason: String, // "manual" | "idle" | "leave" | "beforeRestore"
    pub note: String,
    pub created_at: f64,
    pub digest: String,
    pub record_count: usize,
    pub size_bytes: usize,
}
