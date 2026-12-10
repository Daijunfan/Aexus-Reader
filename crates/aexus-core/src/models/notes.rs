//! Rich comment blocks and native-compatible PDF margin notes.

use serde::{Deserialize, Serialize};
use uuid::Uuid;

use super::geometry::CodablePoint;
use super::{default_one_i32, now_millis};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum CommentBlockKind {
    PlainText,
    Markdown,
    Latex,
    Image,
    Drawing,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CommentBlock {
    pub id: String,
    pub kind: CommentBlockKind,
    #[serde(default)]
    pub content: String,
    #[serde(default)]
    pub image_path: Option<String>,
    #[serde(default)]
    pub drawing_strokes: Vec<Vec<CodablePoint>>,
    pub created_at: f64,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(rename_all = "camelCase")]
pub enum ExtendedNoteDisplayMode {
    Embedded,
    #[default]
    Margin,
    Collapsed,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all="camelCase")]
pub struct PdfNoteStroke {
    pub id: String,
    /// Top-left note-paper points. These do not use the page/crop coordinate system.
    pub points: Vec<CodablePoint>,
    pub color_index: i32,
    pub width: f64,
    #[serde(flatten)] pub extensions: serde_json::Map<String,serde_json::Value>,
}

#[doc(hidden)]
#[derive(Debug, Clone, Default)]
pub struct PdfNoteInput {
    pub(crate) source: Option<std::sync::Arc<serde_json::Value>>,
    pub(crate) native_position: bool, pub(crate) missing_x: bool,
    pub(crate) missing_height: bool, pub(crate) missing_strokes: bool,
}

// Parsing provenance does not participate in note equality.
impl PartialEq for PdfNoteInput { fn eq(&self, _other:&Self)->bool { true } }

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all="camelCase",try_from="serde_json::Value")]
pub struct PdfExtendedNote {
    pub id: String,
    #[serde(rename="documentID")] pub document_id: String,
    #[serde(rename="studySetID")] pub study_set_id: String,
    pub page_index: i32,
    #[serde(rename="sourceExcerptID")] pub source_excerpt_id: Option<String>,
    pub anchor_x: f64,
    pub anchor_y: f64,
    /// Exact original bottom-left MediaBox fractions. Present even when crop clipping changed the displayed point.
    #[serde(rename="anchor",skip_serializing_if="Option::is_none")]
    pub native_anchor: Option<CodablePoint>,
    pub display_mode: ExtendedNoteDisplayMode,
    pub blocks: Vec<CommentBlock>,
    pub strokes: Vec<PdfNoteStroke>,
    pub minimum_height: f64,
    pub revision: i32,
    pub updated_at: f64,
    #[serde(skip)] #[doc(hidden)] pub input: PdfNoteInput,
    #[serde(flatten)] pub extensions: serde_json::Map<String,serde_json::Value>,
}

#[derive(Deserialize)]
#[serde(rename_all="camelCase")]
struct NoteWire {
    id:String, #[serde(rename="documentID")] document_id:String, #[serde(rename="studySetID",default)] study_set_id:String,
    page_index:i32, #[serde(rename="sourceExcerptID")] source_excerpt_id:Option<String>,
    anchor_x:Option<f64>, anchor_y:Option<f64>, anchor:Option<CodablePoint>,
    display_mode:Option<ExtendedNoteDisplayMode>, mode:Option<ExtendedNoteDisplayMode>,
    #[serde(default)] blocks:Vec<CommentBlock>, strokes:Option<Vec<PdfNoteStroke>>,
    minimum_height:Option<f64>, #[serde(default="default_one_i32")] revision:i32, updated_at:Option<f64>,
    #[serde(flatten)] extensions:serde_json::Map<String,serde_json::Value>,
}

impl TryFrom<serde_json::Value> for PdfExtendedNote {
    type Error=serde_json::Error;
    fn try_from(raw:serde_json::Value)->Result<Self,Self::Error> {
        let w=NoteWire::deserialize(&raw)?;
        let input = PdfNoteInput { source:Some(std::sync::Arc::new(raw)), native_position:w.anchor_y.is_none() && w.anchor.is_some(), missing_x:w.anchor_x.is_none(),
            missing_height:w.minimum_height.is_none(),missing_strokes:w.strokes.is_none() };
        let updated_at = w.updated_at.unwrap_or_else(|| w.blocks.iter().map(|b|b.created_at).fold(0.0,f64::max));
        Ok(Self {id:w.id,document_id:w.document_id,study_set_id:w.study_set_id,page_index:w.page_index,source_excerpt_id:w.source_excerpt_id,
            native_anchor:w.anchor,anchor_x:w.anchor_x.or(w.anchor.map(|p|p.x)).unwrap_or(0.5),
            anchor_y:w.anchor_y.or(w.anchor.map(|p|1.0-p.y)).unwrap_or(0.5),display_mode:w.display_mode.or(w.mode).unwrap_or_default(),
            blocks:w.blocks,strokes:w.strokes.unwrap_or_default(),minimum_height:w.minimum_height.unwrap_or(96.0),
            revision:w.revision,updated_at,input,extensions:w.extensions})
    }
}

impl Default for PdfExtendedNote {
    fn default()->Self {
        Self { id:Uuid::new_v4().to_string().to_uppercase(),document_id:String::new(),study_set_id:String::new(),
            page_index:0,source_excerpt_id:None,anchor_x:0.5,anchor_y:0.5,native_anchor:None,
            display_mode:ExtendedNoteDisplayMode::Margin,blocks:Vec::new(),strokes:Vec::new(),minimum_height:96.0,
            revision:0,updated_at:now_millis(),input:PdfNoteInput::default(),extensions:Default::default() }
    }
}

impl PdfExtendedNote {
    /// CLI --x / --y are native PDF fractions. Resolve their display location against the actual page on save.
    pub fn set_native_anchor(&mut self, anchor:CodablePoint) {
        self.native_anchor = Some(anchor);
        self.input.native_position = true;
        self.input.missing_x = false;
    }
}
