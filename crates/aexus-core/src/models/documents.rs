//! Document metadata and persisted reader state.

use serde::{Deserialize, Serialize};
use uuid::Uuid;

use super::{default_one_i32, default_true, now_millis};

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

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TocItem {
    pub id: String,
    pub title: String,
    pub page_index: i32,
    #[serde(default)]
    pub level: i32,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub anchor: Option<String>,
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
    /// UTF-16 offset in the current EPUB chapter, independent of pagination.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub epub_character_offset: Option<u32>,
    #[serde(default)]
    pub custom_toc: Option<Vec<TocItem>>,
    /// Paper style recorded for app-generated blank/lined/grid/dot/cornell notebooks.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub notebook_paper_style: Option<String>,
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
            epub_character_offset: None,
            custom_toc: None,
            notebook_paper_style: None,
        }
    }
}
