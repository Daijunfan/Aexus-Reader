//! Reader page annotations and their drawing defaults.

use serde::{Deserialize, Serialize};

use super::geometry::{
    decode_text_anchor, CodablePoint, CodableRect, ReaderTextGeometryAnchor,
};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum AnnotationKind {
    InkPen,
    HighlighterStroke,
    Rect,
    Ellipse,
    Arrow,
    Line,
    Textbox,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PageAnnotation {
    pub id: String,
    #[serde(rename = "studySetID")]
    pub study_set_id: String,
    #[serde(rename = "documentID")]
    pub document_id: String,
    pub page_index: i32,
    pub kind: AnnotationKind,
    #[serde(default)]
    pub points: Vec<CodablePoint>,
    #[serde(default,deserialize_with="decode_text_anchor",skip_serializing_if="Option::is_none")]
    pub text_geometry_anchor:Option<ReaderTextGeometryAnchor>,
    pub rect: CodableRect,
    #[serde(default)]
    pub color_index: i32,
    #[serde(default = "default_line_width")]
    pub line_width: f64,
    #[serde(default = "default_one_f64")]
    pub opacity: f64,
    #[serde(rename = "linkedNodeID", default)]
    pub linked_node_id: Option<String>,
    pub created_at: f64,
    #[serde(default)]
    pub text_content: Option<String>,
    #[serde(rename = "inkLayerID", default)]
    pub ink_layer_id: Option<String>,
}

fn default_line_width() -> f64 {
    2.5
}

fn default_one_f64() -> f64 {
    1.0
}
