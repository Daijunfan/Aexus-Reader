//! Shared page coordinates and versioned reader text anchors.

use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CodablePoint {
    pub x: f64,
    pub y: f64,
}

#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CodableRect {
    pub x: f64,
    pub y: f64,
    pub width: f64,
    pub height: f64,
    #[serde(default)]
    pub is_normalized: bool,
}

/// A reader source-text position measured in UTF-16 units and local line heights.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all="camelCase")]
pub struct ReaderTextAnchorPoint {
    pub utf16_offset:i64,
    pub dx_in_line_heights:f64,
    pub dy_in_line_heights:f64,
    #[serde(flatten)]
    pub extensions:serde_json::Map<String,serde_json::Value>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all="camelCase")]
pub struct ReaderTextGeometryV1 {
    pub schema_version:i64,
    pub section_index:i64,
    pub utf16_length:i64,
    pub source_text_digest:String,
    pub points:Vec<ReaderTextAnchorPoint>,
    pub rect_corners:Vec<Vec<ReaderTextAnchorPoint>>,
    #[serde(flatten)]
    pub extensions:serde_json::Map<String,serde_json::Value>,
}

/// Other schema versions remain lossless even when their point encoding changes.
#[derive(Debug, Clone, PartialEq, Serialize)]
#[serde(untagged)]
pub enum ReaderTextGeometryAnchor {
    V1(ReaderTextGeometryV1),
    Unknown(serde_json::Value),
}
impl<'de> Deserialize<'de> for ReaderTextGeometryAnchor{
    fn deserialize<D:serde::Deserializer<'de>>(deserializer:D)->Result<Self,D::Error>{
        let raw=serde_json::Value::deserialize(deserializer)?;
        if raw["schemaVersion"].as_i64()==Some(1){
            if let Ok(v)=serde_json::from_value(raw.clone()){return Ok(Self::V1(v));}
        }
        Ok(Self::Unknown(raw))
    }
}
pub(super) fn decode_text_anchor<'de,D:serde::Deserializer<'de>>(de:D)->Result<Option<ReaderTextGeometryAnchor>,D::Error>{
    // Missing means an older writer omitted the field. Explicit null can clear a saved anchor.
    ReaderTextGeometryAnchor::deserialize(de).map(Some)
}
