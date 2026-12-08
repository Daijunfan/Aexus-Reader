use chrono::Utc;
use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use uuid::Uuid;

pub const APP_VERSION: &str = "4.0.0";

pub fn now_millis() -> f64 {
    Utc::now().timestamp_millis() as f64
}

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

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum DocumentFormat {
    Pdf,
    Epub,
    Markdown,
    Image,
    Media,
}

impl DocumentFormat {
    pub fn detect_from_ext(ext: &str) -> Self {
        match ext.trim().trim_start_matches('.').to_ascii_lowercase().as_str() {
            "epub" => Self::Epub,
            "md" | "markdown" | "txt" => Self::Markdown,
            "html" | "htm" | "webarchive" | "rtf" | "rtfd" | "csv" | "docx" | "doc"
            | "pptx" | "ppt" | "xlsx" | "xls" | "pages" | "key" | "numbers" => Self::Pdf,
            "png" | "jpg" | "jpeg" | "webp" | "gif" | "bmp" | "tif" | "tiff" | "heic" | "heif" => {
                Self::Image
            }
            "mp4" | "mov" | "m4v" | "mp3" | "m4a" | "wav" | "aif" | "aiff" | "ogg" | "webm" => Self::Media,
            _ => Self::Pdf,
        }
    }

    pub fn as_str(self) -> &'static str {
        match self {
            Self::Pdf => "pdf",
            Self::Epub => "epub",
            Self::Markdown => "markdown",
            Self::Image => "image",
            Self::Media => "media",
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum ThemePreset {
    LightWhite,
    DarkBlack,
    SoftGray,
    WarmParchment,
    EyeCareGreen,
}

impl Default for ThemePreset {
    fn default() -> Self {
        Self::LightWhite
    }
}

impl ThemePreset {
    pub fn from_str_loose(s: &str) -> Option<Self> {
        match s.trim().to_ascii_lowercase().replace(['-', '_', ' '], "").as_str() {
            "lightwhite" | "light" | "white" | "白色" => Some(Self::LightWhite),
            "darkblack" | "dark" | "black" | "暗黑" => Some(Self::DarkBlack),
            "softgray" | "gray" | "grey" | "灰色" | "柔灰" => Some(Self::SoftGray),
            "warmparchment" | "parchment" | "sepia" | "棕褐色" | "暖纸" => {
                Some(Self::WarmParchment)
            }
            "eyecaregreen" | "green" | "eyecare" | "绿色" | "护眼绿" => {
                Some(Self::EyeCareGreen)
            }
            _ => None,
        }
    }

    pub fn as_str(self) -> &'static str {
        match self {
            Self::LightWhite => "lightWhite",
            Self::DarkBlack => "darkBlack",
            Self::SoftGray => "softGray",
            Self::WarmParchment => "warmParchment",
            Self::EyeCareGreen => "eyeCareGreen",
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum SplitOrientation {
    LeftDocRightMap,
    LeftMapRightDoc,
    TopDocBottomMap,
    TopMapBottomDoc,
}

impl Default for SplitOrientation {
    fn default() -> Self {
        Self::LeftMapRightDoc
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum StudyViewMode {
    SplitDocAndMindMap,
    DocOnly,
    MindMapOnly,
    SplitDocAndOutline,
    OutlineOnly,
    ReviewMode,
}

impl Default for StudyViewMode {
    fn default() -> Self {
        Self::SplitDocAndMindMap
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum MindMapLayoutStyle {
    TreeRight,
    Framework,
    TreeDown,
    Radial,
    Freeform,
}

impl Default for MindMapLayoutStyle {
    fn default() -> Self {
        Self::TreeRight
    }
}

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

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TocItem {
    pub id: String,
    pub title: String,
    pub page_index: i32,
    #[serde(default)]
    pub level: i32,
    #[serde(default)]
    pub children: Vec<TocItem>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(try_from="InkLayerWire", into="InkLayerWire")]
pub struct InkLayerMeta {
    pub id: String,
    pub name: String,
    pub visible: bool,
}

#[derive(Serialize, Deserialize)]
struct InkLayerWire {
    id: String, name: Option<String>, title: Option<String>,
    #[serde(default="default_true")] visible: bool,
}

impl TryFrom<InkLayerWire> for InkLayerMeta {
    type Error = &'static str;
    fn try_from(w: InkLayerWire) -> Result<Self,Self::Error> {
        Ok(Self { id:w.id, name:w.name.or(w.title).ok_or("missing ink layer title")?, visible:w.visible })
    }
}

impl From<InkLayerMeta> for InkLayerWire {
    fn from(l: InkLayerMeta) -> Self {
        Self {id:l.id,title:Some(l.name.clone()),name:Some(l.name),visible:l.visible}
    }
}

fn default_true() -> bool {
    true
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ReaderInkLayerState {
    #[serde(rename = "activeID", default = "default_ink_layer_id")]
    pub active_id: String,
    #[serde(rename = "referenceID", default)]
    pub reference_id: Option<String>,
    #[serde(default)]
    pub custom_layers: Vec<InkLayerMeta>,
    #[serde(default)]
    pub binds_textboxes: bool,
}

fn default_ink_layer_id() -> String {
    "default".to_string()
}

impl Default for ReaderInkLayerState {
    fn default() -> Self {
        Self {
            active_id: "default".to_string(),
            reference_id: None,
            custom_layers: Vec::new(),
            binds_textboxes: false,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PdfReadingFoldBand {
    pub page_index: i32,
    pub from: f64,
    pub to: f64,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PdfReadingFold {
    pub id: String,
    pub title: String,
    #[serde(rename = "chapterID", default)]
    pub chapter_id: Option<String>,
    #[serde(default)]
    pub bands: Vec<PdfReadingFoldBand>,
    #[serde(default = "default_true")]
    pub collapsed: bool,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct VirtualPdfPage {
    pub id: String,
    #[serde(rename = "documentID")]
    pub document_id: String,
    pub page_index: i32,
    #[serde(default)]
    pub source_excerpt_ids: Vec<String>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct VirtualPdfLayout {
    pub pages: Vec<VirtualPdfPage>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(try_from="MediaInfoWire", into="MediaInfoWire")]
pub struct MediaDocumentInfo {
    pub duration_ms: i64,
    pub has_video: bool,
    pub mime_type: Option<String>,
}

#[derive(Serialize, Deserialize)]
#[serde(rename_all="camelCase")]
struct MediaInfoWire {
    duration_ms: Option<i64>, duration_milliseconds: Option<i64>, has_video: bool, mime_type: Option<String>,
}

impl TryFrom<MediaInfoWire> for MediaDocumentInfo {
    type Error = &'static str;
    fn try_from(w: MediaInfoWire) -> Result<Self,Self::Error> {
        Ok(Self {duration_ms:w.duration_ms.or(w.duration_milliseconds).ok_or("missing media duration")?,
            has_video:w.has_video,mime_type:w.mime_type})
    }
}

impl From<MediaDocumentInfo> for MediaInfoWire {
    fn from(info: MediaDocumentInfo) -> Self {
        Self {duration_ms:Some(info.duration_ms),duration_milliseconds:Some(info.duration_ms),has_video:info.has_video,mime_type:info.mime_type}
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AexusDocument {
    pub id: String,
    pub title: String,
    pub file_path: String,
    #[serde(default)]
    pub original_file_path: Option<String>,
    #[serde(default)]
    pub conversion_warnings: Option<Vec<String>>,
    #[serde(default)]
    pub cover_image_path: Option<String>,
    pub format: DocumentFormat,
    #[serde(default = "default_one_i32")]
    pub page_count: i32,
    #[serde(default)]
    pub current_page: i32,
    #[serde(default)]
    pub reading_progress: f64,
    #[serde(default)]
    pub file_size: i64,
    #[serde(rename = "folderID", default)]
    pub folder_id: Option<String>,
    #[serde(default)]
    pub tags: Vec<String>,
    #[serde(default)]
    pub bookmarks: Vec<i32>,
    #[serde(default)]
    pub smart_crop_enabled: bool,
    #[serde(default)]
    pub is_pinned: bool,
    #[serde(default)]
    pub is_trashed: bool,
    pub created_at: f64,
    pub updated_at: f64,
    #[serde(default)]
    pub last_opened_at: Option<f64>,
    #[serde(default)]
    pub ink_layers: Option<ReaderInkLayerState>,
    #[serde(rename = "virtualPDF", default)]
    pub virtual_pdf: Option<VirtualPdfLayout>,
    #[serde(default)]
    pub pdf_reading_folds: Option<Vec<PdfReadingFold>>,
    #[serde(default)]
    pub media_info: Option<MediaDocumentInfo>,
    #[serde(default)]
    pub media_position_milliseconds: Option<i64>,
    #[serde(default)]
    pub custom_toc: Option<Vec<TocItem>>,
}

fn default_one_i32() -> i32 {
    1
}

impl AexusDocument {
    pub fn new(
        title: impl Into<String>,
        file_path: impl Into<String>,
        format: DocumentFormat,
        page_count: i32,
        file_size: i64,
    ) -> Self {
        let now = now_millis();
        Self {
            id: Uuid::new_v4().to_string().to_uppercase(),
            title: title.into(),
            file_path: file_path.into(),
            original_file_path: None,
            conversion_warnings: None,
            cover_image_path: None,
            format,
            page_count: page_count.max(1),
            current_page: 0,
            reading_progress: 0.0,
            file_size,
            folder_id: None,
            tags: Vec::new(),
            bookmarks: Vec::new(),
            smart_crop_enabled: false,
            is_pinned: false,
            is_trashed: false,
            created_at: now,
            updated_at: now,
            last_opened_at: Some(now),
            ink_layers: None,
            virtual_pdf: None,
            pdf_reading_folds: None,
            media_info: None,
            media_position_milliseconds: None,
            custom_toc: None,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ClozeSpan {
    pub id: String,
    #[serde(default = "default_one_i32")]
    pub cloze_index: i32,
    pub location: i32,
    pub length: i32,
    pub answer_text: String,
    #[serde(default)]
    pub hint: Option<String>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum ExcerptKind {
    Text,
    RectImage,
    LassoImage,
    OcrText,
    MediaClip,
}

impl Default for ExcerptKind {
    fn default() -> Self {
        Self::Text
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct MediaTimeRange {
    #[serde(alias = "startMilliseconds")]
    pub start_ms: i64,
    #[serde(alias = "endMilliseconds")]
    pub end_ms: i64,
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
fn decode_text_anchor<'de,D:serde::Deserializer<'de>>(de:D)->Result<Option<ReaderTextGeometryAnchor>,D::Error>{
    // Missing means an older writer omitted the field. Explicit null can clear a saved anchor.
    ReaderTextGeometryAnchor::deserialize(de).map(Some)
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Excerpt {
    pub id: String,
    #[serde(rename = "studySetID")]
    pub study_set_id: String,
    #[serde(rename = "documentID")]
    pub document_id: String,
    pub page_index: i32,
    #[serde(default)]
    pub kind: ExcerptKind,
    #[serde(default)]
    pub text: String,
    #[serde(default)]
    pub ocr_text: Option<String>,
    #[serde(default)]
    pub image_path: Option<String>,
    #[serde(default)]
    pub rects: Vec<CodableRect>,
    #[serde(default,deserialize_with="decode_text_anchor",skip_serializing_if="Option::is_none")]
    pub text_geometry_anchor:Option<ReaderTextGeometryAnchor>,
    #[serde(default)]
    pub color_index: i32,
    #[serde(default)]
    pub cloze_spans: Vec<ClozeSpan>,
    #[serde(rename = "linkedNodeID", default)]
    pub linked_node_id: Option<String>,
    #[serde(default)]
    pub tags: Vec<String>,
    #[serde(default)]
    pub is_emphasis: bool,
    pub created_at: f64,
    pub updated_at: f64,
    #[serde(default)]
    pub comment_text: Option<String>,
    #[serde(default)]
    pub media_range: Option<MediaTimeRange>,
}

impl Excerpt {
    /// Resolve Swift NSRange offsets in UTF-16. Imports can retain stale ranges after OCR edits.
    pub fn effective_cloze_markup(&self) -> String {
        if self.cloze_spans.is_empty() { return self.text.clone(); }
        use std::ops::Range;
        static EXISTING: std::sync::OnceLock<regex::Regex> = std::sync::OnceLock::new();
        let existing = EXISTING.get_or_init(|| regex::Regex::new(r"\{\{[^{}]+\}\}").unwrap());
        let mut occupied: Vec<Range<usize>> = existing.find_iter(&self.text).map(|m| m.range()).collect();
        let mut boundaries = Vec::new();
        let mut units = 0_i64;
        for (byte, ch) in self.text.char_indices() {
            boundaries.push((units, byte));
            units += ch.len_utf16() as i64;
        }
        boundaries.push((units,self.text.len()));
        let to_byte = |offset| boundaries.binary_search_by_key(&offset, |&(u,_)| u).ok().map(|i| boundaries[i].1);
        let mut spans: Vec<_> = self.cloze_spans.iter().collect();
        spans.sort_by_key(|s| (s.location, s.cloze_index));
        let mut insertions = Vec::new();
        for span in spans {
            let offset = i64::from(span.location);
            let available = |r: &Range<usize>| !occupied.iter().any(|other| r.start < other.end && other.start < r.end);
            let direct = to_byte(offset).zip(to_byte(offset + i64::from(span.length)))
                .filter(|(start,end)| start < end).map(|(start,end)| start..end).filter(&available);
            let range = direct.clone().filter(|r| span.answer_text.is_empty() || &self.text[r.clone()] == span.answer_text.as_str())
                .or_else(|| {
                    if span.answer_text.is_empty() { return None; }
                    self.text.match_indices(span.answer_text.as_str()).map(|(byte,s)| byte..byte+s.len())
                        .filter(&available).min_by_key(|r| {
                            let i = boundaries.binary_search_by_key(&r.start, |&(_,b)| b).unwrap();
                            (boundaries[i].0 - offset).abs()
                        })
                }).or_else(|| direct.filter(|_| !self.text.contains("{{")));
            if let Some(range) = range {
                occupied.push(range.clone());
                insertions.push((range,span));
            }
        }
        insertions.sort_by_key(|(r,_)| std::cmp::Reverse(r.start));
        let mut markup = self.text.clone();
        for (range, span) in insertions {
            let answer = if span.answer_text.is_empty() { &self.text[range.clone()] } else { &span.answer_text };
            let hint = span.hint.as_deref().filter(|s| !s.is_empty()).map(|s| format!("::{s}")).unwrap_or_default();
            markup.replace_range(range, &format!("{{{{c{}::{answer}{hint}}}}}",span.cloze_index));
        }
        markup
    }
    pub fn new(
        study_set_id: impl Into<String>,
        document_id: impl Into<String>,
        page_index: i32,
        text: impl Into<String>,
        color_index: i32,
    ) -> Self {
        let now = now_millis();
        Self {
            id: Uuid::new_v4().to_string().to_uppercase(),
            study_set_id: study_set_id.into(),
            document_id: document_id.into(),
            page_index: page_index.max(0),
            kind: ExcerptKind::Text,
            text: text.into(),
            ocr_text: None,
            image_path: None,
            rects: Vec::new(),
            text_geometry_anchor:None,
            color_index: color_index.clamp(0, 15),
            cloze_spans: Vec::new(),
            linked_node_id: None,
            tags: Vec::new(),
            is_emphasis: false,
            created_at: now,
            updated_at: now,
            comment_text: None,
            media_range: None,
        }
    }
}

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

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum ExtendedNoteDisplayMode {
    Embedded,
    Margin,
    Collapsed,
}

impl Default for ExtendedNoteDisplayMode {
    fn default() -> Self {
        Self::Margin
    }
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

/// Add the required Swift spellings to v4 documents and saved study-layer overrides in older raw packages.
pub fn native_reader_fields(value:&mut serde_json::Value) {
    use serde_json::Value;
    fn native_key(obj:&mut serde_json::Map<String,Value>,web:&str,native:&str) {
        if let Some(value)=obj.remove(web) { obj.insert(native.to_owned(),value); }
    }
    fn ink(state:&mut Value) {
        if let Some(layers) = state.get_mut("customLayers").and_then(Value::as_array_mut) {
            for layer in layers {
                if let Some(fields)=layer.as_object_mut() { native_key(fields,"name","title"); }
            }
        }
    }
    match value {
        Value::Object(obj) => {
            if let Some(state) = obj.get_mut("inkLayers") { ink(state); }
            if let Some(states) = obj.get_mut("inkLayersByDocument").and_then(Value::as_object_mut) {
                for state in states.values_mut() { ink(state); }
            }
            if obj.contains_key("documentIDs") && obj.contains_key("layoutStyle") { native_key(obj,"autoOcr","autoOCR"); }
            if let Some(media) = obj.get_mut("mediaInfo").and_then(Value::as_object_mut) {
                native_key(media,"durationMs","durationMilliseconds");
            }
            if let Some(range) = obj.get_mut("mediaRange").and_then(Value::as_object_mut) {
                native_key(range,"startMs","startMilliseconds");
                native_key(range,"endMs","endMilliseconds");
            }
            for child in obj.values_mut() { native_reader_fields(child); }
        }
        Value::Array(items) => { for child in items { native_reader_fields(child); } }
        _ => {}
    }
}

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

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum CrossLinkStyle {
    CurvedArrow,
    Bidirectional,
    Dashed,
}

impl Default for CrossLinkStyle {
    fn default() -> Self {
        Self::CurvedArrow
    }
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

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AttachedPdfNotebook {
    pub id: String,
    #[serde(rename = "sourceDocumentID")]
    pub source_document_id: String,
    #[serde(rename = "notebookDocumentID")]
    pub notebook_document_id: String,
    #[serde(default)]
    pub page_offset: i32,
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
    #[serde(default = "default_true")]
    pub auto_insert_as_child: bool,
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
            auto_insert_as_child: true,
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
