//! Study workspace configuration and attached notebook relationships.

use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use uuid::Uuid;

use super::documents::ReaderInkLayerState;
use super::{default_true, now_millis};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize, Default)]
#[serde(rename_all = "camelCase")]
pub enum SplitOrientation {
    LeftDocRightMap,
    #[default]
    LeftMapRightDoc,
    TopDocBottomMap,
    TopMapBottomDoc,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize, Default)]
#[serde(rename_all = "camelCase")]
pub enum StudyViewMode {
    #[default]
    SplitDocAndMindMap,
    DocOnly,
    MindMapOnly,
    SplitDocAndOutline,
    OutlineOnly,
    ReviewMode,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize, Default)]
#[serde(rename_all = "camelCase")]
pub enum MindMapLayoutStyle {
    #[default]
    TreeRight,
    Framework,
    TreeDown,
    Radial,
    Freeform,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AttachedPdfNotebook {
    // Native v3 identifies a pair by its two documents and offset, without an id.
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub id: String,
    #[serde(rename = "sourceDocumentID")]
    pub source_document_id: String,
    #[serde(rename = "notebookDocumentID")]
    pub notebook_document_id: String,
    #[serde(default)]
    pub page_offset: i32,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize, Default)]
#[serde(rename_all = "camelCase")]
pub enum ExcerptInsertionMode {
    #[default]
    Sibling,
    Child,
    Root,
    Floating,
}

// Keep both wire keys local to this field, without duplicating the StudySet schema.
mod insertion_mode {
    use super::ExcerptInsertionMode;
    use serde::{Deserialize, Deserializer, Serializer};

    #[derive(Deserialize)]
    #[serde(rename_all = "camelCase")]
    struct Wire {
        excerpt_insertion_mode: Option<ExcerptInsertionMode>,
        auto_insert_as_child: Option<bool>,
    }

    pub fn deserialize<'de, D: Deserializer<'de>>(d: D) -> Result<ExcerptInsertionMode, D::Error> {
        let wire = Wire::deserialize(d)?;
        Ok(wire.excerpt_insertion_mode.unwrap_or(match wire.auto_insert_as_child {
            Some(true) => ExcerptInsertionMode::Child,
            Some(false) => ExcerptInsertionMode::Root,
            None => ExcerptInsertionMode::default(),
        }))
    }

    pub fn serialize<S: Serializer>(mode: &ExcerptInsertionMode, s: S) -> Result<S::Ok, S::Error> {
        s.collect_map([("excerptInsertionMode", mode)])
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct StudySet {
    pub id: String,
    pub title: String,
    #[serde(rename = "documentIDs", default)]
    pub document_ids: Vec<String>,
    #[serde(rename = "activeDocumentID", default)]
    pub active_document_id: Option<String>,
    #[serde(default)]
    pub layout_style: MindMapLayoutStyle,
    #[serde(default)]
    pub split_orientation: SplitOrientation,
    #[serde(default = "default_split_ratio")]
    pub split_ratio: f64,
    #[serde(default)]
    pub view_mode: StudyViewMode,
    #[serde(default = "default_true")]
    pub auto_add_to_mind_map: bool,
    #[serde(flatten, with = "insertion_mode")]
    pub excerpt_insertion_mode: ExcerptInsertionMode,
    #[serde(default, alias = "autoOCR")]
    pub auto_ocr: bool,
    #[serde(rename = "folderID", default)]
    pub folder_id: Option<String>,
    #[serde(default)]
    pub tags: Vec<String>,
    #[serde(default)]
    pub is_pinned: bool,
    #[serde(default)]
    pub is_trashed: bool,
    pub created_at: f64,
    pub updated_at: f64,
    #[serde(default)]
    pub ink_layers_by_document: Option<HashMap<String, ReaderInkLayerState>>,
    #[serde(default)]
    pub attached_notebooks: Option<Vec<AttachedPdfNotebook>>,
}

fn default_split_ratio() -> f64 {
    0.54
}

impl StudySet {
    pub fn new(title: impl Into<String>, document_ids: Vec<String>) -> Self {
        let now = now_millis();
        let active_doc = document_ids.first().cloned();
        Self {
            id: Uuid::new_v4().to_string().to_uppercase(),
            title: title.into(),
            document_ids,
            active_document_id: active_doc,
            layout_style: MindMapLayoutStyle::TreeRight,
            split_orientation: SplitOrientation::LeftMapRightDoc,
            split_ratio: 0.54,
            view_mode: StudyViewMode::SplitDocAndMindMap,
            auto_add_to_mind_map: true,
            excerpt_insertion_mode: ExcerptInsertionMode::default(),
            auto_ocr: false,
            folder_id: None,
            tags: Vec::new(),
            is_pinned: false,
            is_trashed: false,
            created_at: now,
            updated_at: now,
            ink_layers_by_document: None,
            attached_notebooks: None,
        }
    }
}
