//! Persisted study graph nodes, frames, and cross-links.

use serde::{Deserialize, Serialize};

use super::geometry::{CodablePoint, CodableRect};
use super::notes::CommentBlock;

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct MindMapNode {
    pub id: String,
    #[serde(rename = "studySetID")]
    pub study_set_id: String,
    #[serde(rename = "parentID", default)]
    pub parent_id: Option<String>,
    #[serde(rename = "childMindMapOwnerID", default)]
    pub child_mind_map_owner_id: Option<String>,
    #[serde(default)]
    pub has_child_mind_map: bool,
    pub title: String,
    #[serde(default)]
    pub body_text: String,
    #[serde(rename = "excerptID", default)]
    pub excerpt_id: Option<String>,
    #[serde(rename = "mergedExcerptIDs", default)]
    pub merged_excerpt_ids: Vec<String>,
    #[serde(rename = "documentID", default)]
    pub document_id: Option<String>,
    #[serde(default)]
    pub page_index: Option<i32>,
    #[serde(default)]
    pub highlight_rect: Option<CodableRect>,
    #[serde(default)]
    pub image_path: Option<String>,
    #[serde(default)]
    pub comments: Vec<CommentBlock>,
    #[serde(default)]
    pub tags: Vec<String>,
    #[serde(default)]
    pub color_index: i32,
    #[serde(default)]
    pub x: f64,
    #[serde(default)]
    pub y: f64,
    #[serde(default = "default_node_w")]
    pub width: f64,
    #[serde(default = "default_node_h")]
    pub height: f64,
    #[serde(default)]
    pub is_collapsed: bool,
    #[serde(default)]
    pub sort_order: i32,
    #[serde(rename = "linkedNodeIDs", default)]
    pub linked_node_ids: Vec<String>,
    pub created_at: f64,
    pub updated_at: f64,
}

fn default_node_w() -> f64 {
    236.0
}
fn default_node_h() -> f64 {
    92.0
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct MindMapFrame {
    pub id: String,
    #[serde(rename = "studySetID")]
    pub study_set_id: String,
    #[serde(rename = "childMindMapOwnerID", default)]
    pub child_mind_map_owner_id: Option<String>,
    pub title: String,
    #[serde(rename = "nodeIDs", default)]
    pub node_ids: Vec<String>,
    pub rect: CodableRect,
    #[serde(default = "default_seven_i32")]
    pub color_index: i32,
    pub created_at: f64,
}

fn default_seven_i32() -> i32 {
    7
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(rename_all = "camelCase")]
pub enum CrossLinkStyle {
    #[default]
    CurvedArrow,
    Bidirectional,
    Dashed,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CrossLink {
    pub id: String,
    #[serde(rename = "studySetID")]
    pub study_set_id: String,
    #[serde(rename = "sourceNodeID")]
    pub source_node_id: String,
    #[serde(rename = "targetNodeID")]
    pub target_node_id: String,
    #[serde(default)]
    pub label: String,
    #[serde(default = "default_eight_i32")]
    pub color_index: i32,
    #[serde(default)]
    pub style: CrossLinkStyle,
    pub control_offset: CodablePoint,
    pub created_at: f64,
}

fn default_eight_i32() -> i32 {
    8
}
